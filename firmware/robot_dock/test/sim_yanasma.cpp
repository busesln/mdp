// sim_yanasma.cpp — sarj_yanasma.h'yi bilgisayarda, basit bir robot + istasyon modeliyle dener.
//
//   g++ -std=c++17 -O2 -Wall -Wextra -I fake -I ../../../protocol -DSARJ_ALICI_SAYISI=2 sim_yanasma.cpp -o sim2 && ./sim2
//
// Model (cm, derece; istasyon yüzü y = 0, robot y > 0 tarafında):
//  - İstasyon: 3 IR LED (orta x=0, "sol" x=+3, "sağ" x=-3; istasyona önden bakana göre), 30 ms'de bir sırayla
//    4 / 7 / 10 darbelik grup, darbe arası 560 µs. Orta LED ±20°, yan LED'ler kendi tarafına 5..75° ışık verir.
//    "bolgesiz" kipte her LED her yöne (±75°) ışık verir (bölge kodu işe yaramaz).
//  - Alıcı: görüş ±60°. 2 gözde gözler orta çizgiden ±1.5 cm, aralarında 2.5 cm perde (karşı taraftaki ışığı
//    ancak ışın perdenin ucunun ilerisinden geçerse görür); 1 gözde boru (±12°). Her darbe grubu %10 kaçırılır.
//  - Robot: tek tekerlekli model, dengeleme gecikmesi (hız 0.25 s, dönüş 0.15 s), dönüş hızı hatası ±%15,
//    dönüş kayması ±3°/s. Yüzü düz: duvara eğik değince itildikçe 25°/s ile yüzüne oturur (30°'ye kadar).
//  - Temas: robot pirinçleri ön yüzde ±4 cm, istasyon pirinçleri x = ±4; her ikisi ±1.5 cm yanal ve ≤1 cm
//    derinlikte (yay) olmalı.
//  - Ortam değişkenleri: N (deneme sayısı), SEPTUM, TUBE, TOL, CENTER (orta LED yarı açısı), MISS, LAG;
//    TRACE için SET=<1..4> TRIAL=<i>; LIST=1 başarısızları yazar.
// Bu model gerçeğin yerini tutmaz; algoritmanın mantık hatalarını ve kaba başarı oranını görmek içindir.
#include <Arduino.h>
#include "../sarj_yanasma.h"
#include <cstdio>
#include <random>
#include <vector>
#include <algorithm>

static const double PI_ = 3.14159265358979323846;
static double rad(double d) { return d * PI_ / 180; }
static double deg(double r) { return r * 180 / PI_; }
static double wrap(double d) { while (d > 180) d -= 360; while (d < -180) d += 360; return d; }

struct Led { double x; int pulses; double lo, hi; };

struct World {
  // robot
  double x = 0, y = 25, psi = -90, v = 0, w = 0;
  double turnScale = 1, turnBias = 0;
  bool zoned = true;
  bool irOn = true;
  std::mt19937 rng{1};
  std::uniform_real_distribution<double> U{0, 1};

  static constexpr double F = 7, HALF_W = 6, BRASS = 4, EYE = 1.5;
  static constexpr double WALL_HALF = 9, WALL_DEPTH = 10;
  // Değiştirilebilir model (ortam değişkenleri): SEPTUM, TUBE, TOL, CENTER, MISS, LAG
  static double env(const char *n, double d) { const char *v = std::getenv(n); return v ? atof(v) : d; }
  double SEPTUM = env("SEPTUM", 2.5), TUBE_HALF = env("TUBE", 12);   // perde 2.5 cm; boru 2.5 cm x 8 mm -> ~±12°
  double TOL = env("TOL", 1.5), MISS = env("MISS", 0.10), LAG = env("LAG", 1.0);

  Led leds[3] = {{0, 4, -env("CENTER", 20), env("CENTER", 20)}, {-3, 7, -75, -5}, {3, 10, 5, 75}};

  void hx(double &cx, double &cy) const { cx = std::cos(rad(psi)); cy = std::sin(rad(psi)); }
  void lx(double &cx, double &cy) const { cx = std::cos(rad(psi + 90)); cy = std::sin(rad(psi + 90)); }

  void eyePos(int i, double &ex, double &ey) const {
    double hxv, hyv, lxv, lyv; hx(hxv, hyv); lx(lxv, lyv);
    double lat = SARJ_ALICI_SAYISI == 2 ? (i == 0 ? EYE : -EYE) : 0;
    ex = x + F * hxv + lat * lxv; ey = y + F * hyv + lat * lyv;
  }

  bool visible(int eye, const Led &L) const {
    if (!irOn) return false;
    double ex, ey; eyePos(eye, ex, ey);
    double dy = ey - 0.5, dx = ex - L.x;
    if (dy <= 0.3) return false;
    double theta = deg(std::atan2(dx, dy));                 // + = istasyona bakana göre sol (+x)
    double lo = zoned ? L.lo : -75, hi = zoned ? L.hi : 75;
    if (theta < lo || theta > hi) return false;
    if (std::hypot(dx, dy) > 200) return false;
    double beta = wrap(deg(std::atan2(0.5 - ey, L.x - ex)) - psi);   // + = robotun solunda
    if (std::fabs(beta) > 60) return false;                          // alıcının kendi görüş açısı
#if SARJ_ALICI_SAYISI == 2
    // Perde: robotun orta çizgisinde, gözlerin önünden SEPTUM cm ileri uzanır. Göz kendi tarafındaki her şeyi,
    // karşı taraftakini ise ancak ışın perdenin ucunun ilerisinden geçiyorsa görür.
    double hxv, hyv, lxv, lyv; hx(hxv, hyv); lx(lxv, lyv);
    double ox = L.x - ex, oy = 0.5 - ey;
    double f = ox * hxv + oy * hyv, l = ox * lxv + oy * lyv;         // göze göre ileri / sol
    double side = eye == 0 ? 1 : -1;                                 // sol göz orta çizginin +EYE solunda
    double lc = l + side * EYE;                                      // orta çizgiye göre sol
    if (side * lc >= 0) return true;                                 // kendi tarafında
    double cross = f * EYE / (EYE + std::fabs(lc));                  // ışının orta çizgiyi kestiği ileri mesafe
    return cross > SEPTUM;
#else
    return std::fabs(beta) <= TUBE_HALF;
#endif
  }

  bool blocked(double nx, double ny, double npsi) const {
    double c = std::cos(rad(npsi)), s = std::sin(rad(npsi));
    double lc = std::cos(rad(npsi + 90)), ls = std::sin(rad(npsi + 90));
    for (int k = -1; k <= 1; k += 2) {
      double cx = nx + F * c + k * HALF_W * lc, cy = ny + F * s + k * HALF_W * ls;
      if (cy < 0 && cy > -WALL_DEPTH && std::fabs(cx) <= WALL_HALF) return true;
    }
    return false;
  }

  bool contact() const {
    double hxv, hyv, lxv, lyv; hx(hxv, hyv); lx(lxv, lyv);
    double fx = x + F * hxv, fy = y + F * hyv;
    double lbx = fx + BRASS * lxv, lby = fy + BRASS * lyv;    // robotun sol pirinci -> istasyon x=+4
    double rbx = fx - BRASS * lxv, rby = fy - BRASS * lyv;
    return lby <= 1.0 && rby <= 1.0 && std::fabs(lbx - 4) <= TOL && std::fabs(rbx + 4) <= TOL;
  }

  void physics(double dt) {
    double vc = sarjMotorlarDursun() ? 0 : sarjIleri * 8.0;
    double wc = sarjMotorlarDursun() ? 0 : -sarjDonus * SARJ_DONUS_DPS * turnScale + turnBias;
    if (!sarjKontrolde()) { vc = 0; wc = 0; }
    v += (vc - v) * std::min(1.0, dt / (0.25 * LAG));
    w += (wc - w) * std::min(1.0, dt / (0.15 * LAG));
    double npsi = wrap(psi + w * dt);
    double nx = x + v * dt * std::cos(rad(npsi)), ny = y + v * dt * std::sin(rad(npsi));
    if (!blocked(nx, ny, npsi)) { x = nx; y = ny; psi = npsi; return; }
    if (!blocked(x, y, npsi)) psi = npsi;
    double phi = wrap(psi + 90);                             // duvara dik olmaktan sapma
    if (v > 0.5 && std::fabs(phi) <= 30 && std::fabs(phi) > 0.2) {
      double step = std::min(std::fabs(phi), 25 * dt) * (phi > 0 ? -1 : 1);
      if (!blocked(x, y, psi + step)) psi = wrap(psi + step);
      double nx2 = x + 0.3 * v * dt * std::cos(rad(psi)), ny2 = y + 0.3 * v * dt * std::sin(rad(psi));
      if (!blocked(nx2, ny2, psi)) { x = nx2; y = ny2; }
    }
  }
};

static World W;
static bool burstSeen[2][3];

// 1 ms ilerlet: IR darbeleri (kesme), fizik, ADC.
static void tick1ms() {
  uint64_t t0 = fake::now_us;
  for (int k = 0; k < 3; k++) {
    uint64_t cyc = 30000, start = (uint64_t)k * 10000;
    uint64_t base = (t0 / cyc) * cyc + start;
    for (uint64_t b = base >= cyc ? base - cyc : base; b < t0 + 1000; b += cyc) {
      for (int p = 0; p < W.leds[k].pulses; p++) {
        uint64_t tp = b + (uint64_t)p * 560;
        if (tp < t0 || tp >= t0 + 1000) continue;
        if (p == 0) for (int e = 0; e < SARJ_ALICI_SAYISI; e++) burstSeen[e][k] = W.U(W.rng) > W.MISS;
        fake::now_us = tp;
        for (int e = 0; e < SARJ_ALICI_SAYISI; e++)
          if (burstSeen[e][k] && W.visible(e, W.leds[k])) {
            void (*f)() = fake::isr[e == 0 ? SARJ_PIN_SOL : SARJ_PIN_SAG];
            if (f) f();
          }
      }
    }
  }
  fake::now_us = t0 + 1000;
  W.physics(0.001);
  fake::adc_mv[SARJ_PIN_VOLT] = W.contact() ? (uint32_t)(29000 / SARJ_BOLUCU) : 0;
}
static bool TRACE = std::getenv("TRACE") != nullptr;
static const char *adimAdi[] = {"ARA","GIT","KOR","GENISLIK","ORTALA","KENAR","OFSET_DON","OFSET_GIT","GERI"};
static void run(uint32_t ms) {
  for (uint32_t i = 0; i < ms; i++) {
    tick1ms(); if (i % 2 == 0) sarjGuncelle();
    if (TRACE && millis() % 200 == 0)
      std::printf("    t=%6.2f %-5s %-9s x=%6.1f y=%5.1f psi=%7.1f ileri=%5.2f donus=%5.2f gor=%d%d bolge=%s\n",
        millis()/1000.0, sarjDurumAdi(), adimAdi[sarjAdim], W.x, W.y, W.psi, sarjIleri, sarjDonus,
        sarjGoruyor(0, millis()), SARJ_ALICI_SAYISI==2 ? sarjGoruyor(1, millis()) : 0, sarjBolgeAdi());
  }
}

static int failures = 0;
static void check(bool ok, const char *what) {
  std::printf("  [%s] %s\n", ok ? "OK" : "HATA", what);
  if (!ok) failures++;
}

struct Stats { int n = 0, ok = 0, err = 0; std::vector<double> times; };

static Stats trials(int n, bool zoned, double headNoise, double rMin, double rMax, double aMax, unsigned seed) {
  Stats s; W.rng.seed(seed); W.zoned = zoned;
  for (int i = 0; i < n; i++) {
    sarjIptal(); W.irOn = false; W.y = 200; run(400); W.irOn = true;
    double r = rMin + (rMax - rMin) * W.U(W.rng), a = (2 * W.U(W.rng) - 1) * aMax;
    W.x = r * std::sin(rad(a)); W.y = r * std::cos(rad(a));
    double toStation = deg(std::atan2(-W.y, -W.x));
    W.psi = wrap(toStation + (2 * W.U(W.rng) - 1) * headNoise);
    W.v = W.w = 0;
    W.turnScale = 0.85 + 0.30 * W.U(W.rng); W.turnBias = (2 * W.U(W.rng) - 1) * 3;
    static int setNo = 0; if (i == 0) setNo++;
    const char *tt = std::getenv("TRIAL"), *ts = std::getenv("SET");
    TRACE = tt && ts && atoi(tt) == i && atoi(ts) == setNo;
    if (TRACE) std::printf("  -- deneme %d: x=%.1f y=%.1f psi=%.1f olcek=%.2f kayma=%.2f\n", i, W.x, W.y, W.psi, W.turnScale, W.turnBias);
    sarjBaslat();
    uint32_t t0 = millis();
    bool done = false;
    while (millis() - t0 < 35000) {
      run(10);
      if (sarjOluyor() && sarjMotorlarDursun()) { done = true; break; }
      if (sarjHata()) break;
    }
    if (std::getenv("LIST") && !done) std::printf("    fail set? i=%d son x=%.1f y=%.1f psi=%.1f durum=%s adim=%s\n", i, W.x, W.y, W.psi, sarjDurumAdi(), adimAdi[sarjAdim]);
    s.n++;
    if (done) { s.ok++; s.times.push_back((millis() - t0) / 1000.0); }
    else if (sarjHata()) s.err++;
  }
  return s;
}

static void report(const char *name, const Stats &s) {
  std::vector<double> t = s.times; std::sort(t.begin(), t.end());
  double mean = 0; for (double v : t) mean += v; if (!t.empty()) mean /= t.size();
  double p90 = t.empty() ? 0 : t[(size_t)(0.9 * (t.size() - 1))];
  std::printf("  %-44s %5.1f%%  (%d/%d, IR_NOT_FOUND %d)  ort %.1f s, %%90 %.1f s\n",
              name, 100.0 * s.ok / s.n, s.ok, s.n, s.err, mean, p90);
}

int main() {
  std::printf("sarj_yanasma.h simülasyonu — %d IR alıcı\n", SARJ_ALICI_SAYISI);
  sarjKur();
  run(100);

  // --- 1) Temel: tam karşıdan
  std::printf("\n1) Durum makinesi\n");
  W.zoned = true; W.x = 0; W.y = 25; W.psi = -90; W.turnScale = 1; W.turnBias = 0;
  check(sarjMod(MDP_MODE_BALANCE) == MDP_MODE_BALANCE && !sarjKontrolde(), "başta BOS, mod BALANCE");
  sarjBaslat(); run(50);
  check(sarjMod(MDP_MODE_BALANCE) == MDP_MODE_DOCKING, "sarjBaslat -> mod DOCKING");
  uint32_t t0 = millis();
  while (!sarjOluyor() && millis() - t0 < 30000) run(10);
  check(sarjOluyor(), "tam karşıdan 25 cm: yanaştı");
  std::printf("     süre %.1f s\n", (millis() - t0) / 1000.0);
  uint32_t tc = millis();
  while (!sarjMotorlarDursun() && millis() - tc < 2000) run(5);
  check(sarjMotorlarDursun() && millis() - tc <= 400, "temas kararlı -> motorlar ≤0.4 s içinde durdu");
  check(sarjMod(0) == MDP_MODE_DOCKED, "mod DOCKED");
  check((sarjBayraklar() & (MDP_FLAG_DOCK_5V | MDP_FLAG_CHG)) == (MDP_FLAG_DOCK_5V | MDP_FLAG_CHG), "DOCK_5V + CHG bayrakları");

  if (std::getenv("ONLY1")) return 0;
  // --- 2) Elle çekme / geri koyma (C3 madde 4) — oturduktan bir süre sonra
  run(3000);
  check(sarjOluyor() && sarjMotorlarDursun(), "3 s sonra hâlâ istasyonda, motorlar duruyor");
  double px = W.x, py = W.y, ppsi = W.psi;
  W.y += 6;                                                // elle 6 cm geri çek
  uint32_t tp = millis();
  while (sarjMotorlarDursun() && millis() - tp < 1000) run(1);
  check(!sarjMotorlarDursun() && millis() - tp <= 150, "çekilince ≤150 ms içinde denge geri geldi");
  run(200);
  check(!sarjOluyor() && sarjBayraklar() == 0 && sarjKontrolde(), "çekili: istasyonda değil, bayraklar 0, yerinde bekliyor");
  check(std::fabs(sarjIleri) < 1e-6 && std::fabs(sarjDonus) < 1e-6, "çekiliyken kendiliğinden hareket etmiyor");
  W.x = px; W.y = py; W.psi = ppsi;                        // geri koy
  uint32_t tr = millis();
  while (!sarjOluyor() && millis() - tr < 5000) run(1);
  check(sarjOluyor() && millis() - tr <= 300, "geri konunca ≤0.3 s içinde yeniden istasyonda");

  // --- 3) Temas zıplaması
  W.y += 6; run(40); W.x = px; W.y = py; W.psi = ppsi; run(100);
  check(sarjOluyor(), "40 ms'lik temas kesintisi istasyondan çıkarmıyor");

  // --- 4) Eldiven iptali ve elle konma
  W.y += 6; run(300); sarjIptal(); run(50);
  check(!sarjKontrolde(), "sarjIptal -> eldiven kontrolü geri");
  W.x = px; W.y = py; W.psi = ppsi; run(300);
  check(sarjOluyor(), "BOS iken temas olursa (elle/eldivenle) istasyonda sayılır");
  run(3000); sarjIptal(); run(500);
  check(!sarjKontrolde() && !sarjMotorlarDursun(), "istasyondayken sarjIptal -> ayrılabilir (temas sürse de tekrar yakalamaz)");

  // --- 5) Görmezse 30 s sonra IR_NOT_FOUND
  sarjIptal(); W.irOn = false; W.y = 200; run(400);
  sarjBaslat(); run(31000);
  check(sarjHata() == MDP_FAULT_IR_NOT_FOUND && !sarjKontrolde(), "IR yoksa 30 s sonra MDP_FAULT_IR_NOT_FOUND ve durur");
  W.irOn = true;

  // --- 6) Başarı oranları
  std::printf("\n2) Yaklaşma bölgesinden rastgele başlangıç (yarıçap 15-30 cm, eksenden ±45°), 300'er deneme\n");
  int N = std::getenv("N") ? atoi(std::getenv("N")) : 300;
  Stats a = trials(N, true, 30, 15, 30, 45, 11);  report("bölge kodlu, yön ±30°", a);
  Stats b = trials(N, true, 90, 15, 30, 45, 12);  report("bölge kodlu, yön ±90°", b);
  Stats c = trials(N, false, 30, 15, 30, 45, 13); report("bölgesiz (yalnız istasyona yönel), yön ±30°", c);
  Stats d = trials(N, true, 15, 25, 30, 0, 14);   report("tam karşıdan 25-30 cm, yön ±15°", d);

  // Eşikler bu modelde ölçülen değerlerin biraz altında: algoritma bozulursa test düşsün.
  check(d.ok >= 0.97 * d.n, "tam karşıdan başarı ≥ %97");
#if SARJ_ALICI_SAYISI == 2
  check(a.ok >= 0.95 * a.n, "yaklaşma bölgesinin tamamından (yön ±30°) başarı ≥ %95");
  check(b.ok >= 0.92 * b.n, "yaklaşma bölgesinin tamamından (yön ±90°) başarı ≥ %92");
#else
  std::printf("  (tek alıcı: yandan başarı düşük; iki alıcı önerilir)\n");
#endif

  std::printf("\n%s (%d hata)\n", failures ? "BAŞARISIZ" : "TAMAM", failures);
  return failures ? 1 : 0;
}
