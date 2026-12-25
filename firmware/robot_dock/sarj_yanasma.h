/*
  sarj_yanasma.h — ROBOT TARAFI: IR ile şarj istasyonuna otonom yanaşma (ESP32, Arduino core 3.3.13)

  Şartname v14 §4.3 / C3:
    1) 30 cm yarıçaplı, 90°'lik yaklaşma bölgesinden istasyonu IR ile bulur ve ona yönelir (insan/eldiven yok).
    2) Yaklaşırken yönünü ve hızını kendisi ayarlar, şarj konumuna hizalanıp yanaşır.
    3) Temas olunca durur; temas kararlı olunca motorlar durdurulur (enerjili tutulur), şarj ≤5 s içinde başlar.
    4) Elle çekilince denge hemen geri gelir; geri konunca kendiliğinden yeniden "istasyonda" olur.
  Şarj göstergesi (LED) donanımdır, bu kod onu YAKMAZ (şartname: yazılımla bağımsız sürülemez).

  Mevcut denge koduna eklenir. delay() yok, denge döngüsünü bekletmez. Tek dosya; 1 veya 2 IR alıcı.

  ---------------------------------------------------------------------------------------------------------
  BAĞLANTI (pinleri #include'dan ÖNCE #define ile değiştirebilirsiniz)
    IR alıcı (TSOP38238 / VS1838B; bombeli yüz size, bacaklar aşağı: sol OUT, orta GND, sağ VCC=3V3)
      2 alıcı:  sol OUT -> GPIO32, sağ OUT -> GPIO33   (yan yana 3-4 cm, aralarında 2-3 cm ışık geçirmez perde)
      1 alıcı:  OUT -> GPIO32                          (önünde 2-3 cm ışık geçirmez boru, robotun tam ortasında)
      Yerden ~3 cm, dümdüz öne baksın. Sol/sağ = robotun ARKASINDAN bakınca.
    Temas voltajı: XL4015 IN+ -> 100k -> GPIO34 -> 10k -> GND   (ADC1 pini olmalı: 32..39)
    (İsteğe bağlı) Gerçek şarj sinyali: şarj akımı algılayıcısının dijital çıkışı -> SARJ_PIN_CHG
      Yoksa CHG bayrağı "temas voltajı var" ile doldurulur (raporda yaklaşık olduğunu belirtin).

  KULLANIM
    #define SARJ_ALICI_SAYISI 2          // 1 veya 2 (varsayılan 2)
    #include "sarj_yanasma.h"

    setup():  sarjKur();
    Eldivenden MDP_CMD_DOCK gelince (robot yaklaşma bölgesinde):  sarjBaslat();
    Eldivenden başka bir hareket komutu gelince:                     sarjIptal();
    loop():
      sarjGuncelle();                                   // her turda (≤ 5 ms aralıkla) çağır
      if (sarjKontrolde()) {                            // yanaşma/istasyonda: eldiven komutlarını YOK SAY
        hedefHiz   = sarjIleri * YAVAS_HIZ;             // sarjIleri: -1 (geri) .. +1 (ileri), ~8 cm/s
        hedefDonus = sarjDonus * YAVAS_DONUS;           // sarjDonus: -1 (sol) .. +1 (sağ), SARJ_DONUS_DPS ile aynı
      }
      motorlarAdimAtmasin = sarjMotorlarDursun();       // true: adım atmayı kes, A4988 ENABLE LOW (enerjili) kalsın
    Telemetri (protocol.h):
      t.flags |= sarjBayraklar();                       // MDP_FLAG_DOCK_5V, MDP_FLAG_CHG
      t.mode   = sarjMod(normalMod);                    // yanaşırken DOCKING, istasyonda DOCKED
      if (sarjHata()) t.fault = sarjHata();             // 30 s'de bulamazsa MDP_FAULT_IR_NOT_FOUND
      Not: sarj bayrakları değişince olay paketi (MDP_PKT_CHARGE_EVENT) gönderin (ROBOT_ENTEGRASYON.md §5).

  İSTASYON (istasyon ekibinden): 3 IR LED yan yana, 38 kHz, yerden 3 cm. Darbe grubu sayısı:
    orta 4, sağ 7, sol 10 (istasyona ÖNDEN bakınca). Yan LED'ler kendi taraflarına bakıyorsa robot hangi
    tarafta olduğunu bilir ve eksene yaklaşıp DİK yanaşır. Kontrol: istasyona önden bakarken solunda dur,
    robot_dock.ino seri ekranında "bolge=SOL" görmelisin. Ters çıkarsa SARJ_BOLGE_YONU -1; bölge kodları
    güvenilmezse 0 (o zaman doğrudan istasyona yönelir).
  ---------------------------------------------------------------------------------------------------------
*/
#pragma once
#include <Arduino.h>
#include <protocol.h>

#ifndef SARJ_ALICI_SAYISI
#define SARJ_ALICI_SAYISI 2
#endif
#if SARJ_ALICI_SAYISI != 1 && SARJ_ALICI_SAYISI != 2
#error "SARJ_ALICI_SAYISI 1 veya 2 olmali"
#endif
#ifndef SARJ_PIN_SOL
#define SARJ_PIN_SOL 32            // 1 alıcıda tek alıcının pini
#endif
#ifndef SARJ_PIN_SAG
#define SARJ_PIN_SAG 33
#endif
#ifndef SARJ_PIN_VOLT
#define SARJ_PIN_VOLT 34
#endif
#ifndef SARJ_PIN_CHG
#define SARJ_PIN_CHG -1            // -1 = yok
#endif
#ifndef SARJ_CHG_AKTIF
#define SARJ_CHG_AKTIF LOW
#endif
#ifndef SARJ_BOLGE_YONU
#define SARJ_BOLGE_YONU 1          // 1 normal, -1 ters, 0 bölge kodunu kullanma
#endif
#ifndef SARJ_DONUS_DPS
#define SARJ_DONUS_DPS 45.0f       // sarjDonus = ±1 iken robotun gerçek dönüş hızı (°/s) — ölçüp yazın
#endif
#ifndef SARJ_TEMASTA_YAKALA
#define SARJ_TEMASTA_YAKALA 1      // 1: yanaşma dışında da temas olunca (elle/eldivenle) "istasyonda" say
#endif

// ---- Ayarlar ----------------------------------------------------------------------------------------------
static const float    SARJ_ESIK_V     = 15.0f;   // pirinçler değince ~29 V
static const float    SARJ_BOLUCU     = 11.0f;   // (100k + 10k) / 10k
static const uint32_t SARJ_TEMAS_MS   = 100;     // temas bu kadar sürerse "değdi"
static const uint32_t SARJ_KOPMA_MS   = 100;     // temas bu kadar yoksa "koptu" (denge hemen geri gelsin)
static const uint32_t SARJ_SABIT_MS   = 300;     // değdikten bu kadar sonra motorlar durur (şartname: "once stable")
static const uint32_t SARJ_OTURMA_MS  = 2000;    // yanaşmadan sonraki bu süre içinde temas koparsa "oturamadı", tekrar it
static const uint32_t SARJ_SURE_MS    = 30000;   // bu sürede yanaşamazsa bırak -> MDP_FAULT_IR_NOT_FOUND
static const uint32_t SARJ_TAZE_MS    = 200;     // bir göz bu kadar süredir istasyonu görmüyorsa "görmüyor"
static const uint32_t SARJ_BOLGE_MS   = 800;     // bölge kodu bu kadar süre geçerli (tek göz)
static const uint32_t SARJ_YANAL_MS =
#ifdef SARJ_YANAL_MS_AYAR
  SARJ_YANAL_MS_AYAR;
#else
  300;
#endif     // yanal konum için bölge kodu penceresi (iki göz)
static const float SARJ_ARA_DONUS =
#ifdef SARJ_ARA_DONUS_AYAR
  SARJ_ARA_DONUS_AYAR;
#else
  0.6f;
#endif    // ararken dönüş komutu
static const float    SARJ_OFSET_DER  = 35.0f;   // yandaysa eksene doğru bu kadar sap
static const uint32_t SARJ_OFSET_MS   = 1500;    // sapınca en çok bu kadar düz git (~12 cm)
static const uint8_t  SARJ_OFSET_EN_COK = 3;     // bir denemede en çok kaç kez eksene yaklaş (tek göz)
static const uint32_t SARJ_TAKILDI_MS =
#ifdef SARJ_TAKILDI_MS_AYAR
  SARJ_TAKILDI_MS_AYAR;
#else
  7000;
#endif    // bu kadar ileri gidip değmediyse geri çekil
static const uint32_t SARJ_GERI_MS =
#ifdef SARJ_GERI_MS_AYAR
  SARJ_GERI_MS_AYAR;
#else
  2500;
#endif    // geri çekilme süresi (~20 cm: orta ışını yeniden yakalasın)
static const uint8_t SARJ_DENEME_EN_COK =
#ifdef SARJ_DENEME_EN_COK_AYAR
  SARJ_DENEME_EN_COK_AYAR;
#else
  5;
#endif    // geri çekilip yeniden deneme sayısı
static const uint32_t SARJ_KOR_MS =
#ifdef SARJ_KOR_MS_AYAR
  SARJ_KOR_MS_AYAR;
#else
  800;
#endif    // dibe gelince ışık kaybolursa bu kadar düz devam et
#if SARJ_ALICI_SAYISI == 2
static const float SARJ_KP =
#ifdef SARJ_KP_AYAR
  SARJ_KP_AYAR;
#else
  1.0f;
#endif    // iki göz farkından dönüş
static const float SARJ_FILTRE_S =
#ifdef SARJ_FILTRE_S_AYAR
  SARJ_FILTRE_S_AYAR;
#else
  0.15f;
#endif   // göz farkı yumuşatma zaman sabiti
static const float SARJ_YANAL_KAZANC =
#ifdef SARJ_YANAL_KAZANC_AYAR
  SARJ_YANAL_KAZANC_AYAR;
#else
  0.7f;
#endif  // yandayken ışığı ne kadar yan gözde tutsun (0..1)
#else
static const uint32_t SARJ_DUZ_MS     = 1200;    // tek gözde bu kadar düz gidince yeniden ortala
static const uint8_t  SARJ_ORTALA_EN_COK = 2;
#endif

// ---- Durum ------------------------------------------------------------------------------------------------
enum SarjDurum { SARJ_BOS, SARJ_ARA, SARJ_YANAS, SARJ_TAMAM, SARJ_KOPTU, SARJ_HATA };
enum SarjAdim  { ADIM_ARA, ADIM_GIT, ADIM_KOR, ADIM_GENISLIK, ADIM_ORTALA, ADIM_KENAR,
                 ADIM_OFSET_DON, ADIM_OFSET_GIT, ADIM_GERI };
enum SarjKod   { KOD_ORTA = 0, KOD_SAG = 1, KOD_SOL = 2 };   // istasyona önden bakınca

struct SarjGoz {
  volatile uint32_t sonKenar = 0;   // µs
  volatile uint8_t  sayi = 0;
  uint32_t gorme = 0;               // ms
  bool gordu = false;
};

static SarjGoz sarjGoz[SARJ_ALICI_SAYISI];
static portMUX_TYPE sarjKilit = portMUX_INITIALIZER_UNLOCKED;
static uint32_t sarjKodT[3] = {0, 0, 0};
static bool     sarjKodVar[3] = {false, false, false};

static SarjDurum sarjDurum = SARJ_BOS;
static SarjAdim  sarjAdim = ADIM_ARA;
static float sarjIleri = 0, sarjDonus = 0, sarjVolt = 0;
static bool  sarjTemasHam = false, sarjTemas = false, sarjTemasEski = false, sarjMotorDur = false, sarjOtonom = false;
static uint32_t sarjT0 = 0, sarjAdimT = 0, sarjTamamT = 0, sarjDegisimT = 0, sarjVoltT = 0, sarjSonT = 0;
static float sarjYon = 1;                 // arama yönü: -1 sol, +1 sağ
static uint8_t sarjDeneme = 0;
#if SARJ_ALICI_SAYISI == 2
static float sarjFark = 0;                // yumuşatılmış (sol - sağ)
static uint32_t sarjIkisiT = 0;           // iki göz birlikte en son ne zaman gördü
static uint32_t sarjSonGorme = 0;         // herhangi bir göz en son ne zaman gördü
static bool sarjDipte = false;            // istasyonun dibinde ışığı kaybetti (kör itme yapıldı)
#else
static uint32_t sarjIlkGorme = 0, sarjDonSure = 0, sarjTaramaSinir = 0;
static uint8_t sarjOrtalama = 0, sarjOfsetSay = 0;
static int8_t sarjOfsetYon = 0;
static float sarjOfsetDer = SARJ_OFSET_DER;
#endif

// ---- IR çözme ---------------------------------------------------------------------------------------------
static inline void IRAM_ATTR sarjKenar(SarjGoz &g) {
  portENTER_CRITICAL_ISR(&sarjKilit);
  g.sonKenar = micros();
  if (g.sayi < 50) g.sayi = g.sayi + 1;
  portEXIT_CRITICAL_ISR(&sarjKilit);
}
static void IRAM_ATTR sarjKesme0() { sarjKenar(sarjGoz[0]); }
#if SARJ_ALICI_SAYISI == 2
static void IRAM_ATTR sarjKesme1() { sarjKenar(sarjGoz[1]); }
#endif

// Darbe grubu bitince (4 ms sessizlik) sayısına bakar: 4 orta, 7 sağ, 10 sol.
static void sarjCoz(SarjGoz &g, uint32_t t) {
  uint8_t n = 0;
  portENTER_CRITICAL(&sarjKilit);
  if (g.sayi && (uint32_t)(micros() - g.sonKenar) > 4000) { n = g.sayi; g.sayi = 0; }
  portEXIT_CRITICAL(&sarjKilit);
  int kod = (n >= 3 && n <= 5) ? KOD_ORTA : (n >= 6 && n <= 8) ? KOD_SAG : (n >= 9 && n <= 11) ? KOD_SOL : -1;
  if (kod < 0) return;
  g.gorme = t; g.gordu = true;
  sarjKodT[kod] = t; sarjKodVar[kod] = true;
}
static bool sarjGoruyor(int i, uint32_t t) {
  return sarjGoz[i].gordu && (uint32_t)(t - sarjGoz[i].gorme) < SARJ_TAZE_MS;
}
static bool sarjKodYeni(int k, uint32_t t) { return sarjKodVar[k] && (uint32_t)(t - sarjKodT[k]) < SARJ_BOLGE_MS; }

// Robot istasyon ekseninin hangi tarafında: +1 sol kodu (istasyona bakana göre solda), -1 sağ, 0 orta/bilinmiyor.
static int sarjBolge(uint32_t t) {
  if (sarjKodYeni(KOD_ORTA, t)) return 0;
  bool sl = sarjKodYeni(KOD_SOL, t), sg = sarjKodYeni(KOD_SAG, t);
  if (sl && !sg) return 1;
  if (sg && !sl) return -1;
  return 0;
}
// Not: istasyonun SOLUNDAKİ (önden bakana göre) robot için eksen robotun SAĞINDA kalır;
// bu yüzden yanal konum +1 iken robot sağa açı verir (ışığı sol gözde / solda tutar).

// Yanal konum tahmini (son SARJ_YANAL_MS): 0 = eksende (yalnız orta), ±0.5 = orta + bir yan, ±1 = yalnız bir yan.
// + = istasyona bakana göre solda.
static float sarjYanalPencere(uint32_t t, uint32_t pencere) {
  bool o = sarjKodVar[KOD_ORTA] && (uint32_t)(t - sarjKodT[KOD_ORTA]) < pencere;
  bool sl = sarjKodVar[KOD_SOL] && (uint32_t)(t - sarjKodT[KOD_SOL]) < pencere;
  bool sg = sarjKodVar[KOD_SAG] && (uint32_t)(t - sarjKodT[KOD_SAG]) < pencere;
  float y = (sl ? 1.0f : 0.0f) - (sg ? 1.0f : 0.0f);
  return o ? 0.5f * y : y;
}
static inline float sarjYanal(uint32_t t) { return sarjYanalPencere(t, SARJ_YANAL_MS); }

static void sarjGec(SarjAdim a) { sarjAdim = a; sarjAdimT = millis(); }
static inline float sarjSinirla(float v) { return v > 1 ? 1 : (v < -1 ? -1 : v); }
static uint32_t sarjDonusMs(float derece) { return (uint32_t)(derece / (SARJ_ARA_DONUS * SARJ_DONUS_DPS) * 1000.0f); }

// ---- Dış arayüz -------------------------------------------------------------------------------------------
void sarjKur() {
  pinMode(SARJ_PIN_SOL, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(SARJ_PIN_SOL), sarjKesme0, FALLING);
#if SARJ_ALICI_SAYISI == 2
  pinMode(SARJ_PIN_SAG, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(SARJ_PIN_SAG), sarjKesme1, FALLING);
#endif
#if SARJ_PIN_CHG >= 0
  pinMode(SARJ_PIN_CHG, INPUT_PULLUP);
#endif
}

void sarjBaslat() {
  if (sarjDurum == SARJ_TAMAM) return;          // zaten istasyonda
  sarjDurum = SARJ_ARA; sarjT0 = millis();
  sarjDeneme = 0; sarjMotorDur = false;
#if SARJ_ALICI_SAYISI == 2
  sarjFark = 0; sarjDipte = false;
#else
  sarjOfsetSay = 0;
  sarjTaramaSinir = sarjDonusMs(40); sarjOrtalama = 0;   // önce ±40°, sonra her seferinde iki katı
#endif
  sarjGec(ADIM_ARA);
}
void sarjIptal() { sarjDurum = SARJ_BOS; sarjIleri = sarjDonus = 0; sarjMotorDur = false; }

bool sarjCalisiyor()      { return sarjDurum == SARJ_ARA || sarjDurum == SARJ_YANAS; }   // arıyor/yanaşıyor
bool sarjOluyor()         { return sarjDurum == SARJ_TAMAM; }                           // istasyonda, temas var
bool sarjKontrolde()      { return sarjCalisiyor() || sarjDurum == SARJ_TAMAM || sarjDurum == SARJ_KOPTU; }
bool sarjMotorlarDursun() { return sarjMotorDur; }
bool sarjTemasVar()       { return sarjTemas; }

uint8_t sarjBayraklar() {
  uint8_t f = 0;
  if (sarjTemas) f |= MDP_FLAG_DOCK_5V;
#if SARJ_PIN_CHG >= 0
  if (digitalRead(SARJ_PIN_CHG) == SARJ_CHG_AKTIF) f |= MDP_FLAG_CHG;
#else
  if (sarjTemas) f |= MDP_FLAG_CHG;             // yaklaşık: temas voltajı var = şarj devresi besleniyor
#endif
  return f;
}
uint8_t sarjMod(uint8_t normalMod) {
  if (sarjCalisiyor()) return MDP_MODE_DOCKING;
  if (sarjDurum == SARJ_TAMAM) return MDP_MODE_DOCKED;
  return normalMod;
}
uint8_t sarjHata() { return sarjDurum == SARJ_HATA ? MDP_FAULT_IR_NOT_FOUND : MDP_FAULT_NONE; }

const char *sarjDurumAdi() {
  static const char *ad[] = {"BOS", "ARA", "YANAS", "TAMAM", "KOPTU", "HATA"};
  return ad[sarjDurum];
}
const char *sarjBolgeAdi() {
  int b = sarjBolge(millis());
  return b > 0 ? "SOL" : b < 0 ? "SAG" : (sarjKodYeni(KOD_ORTA, millis()) ? "ORTA" : "-");
}

// ---- Adımlar ----------------------------------------------------------------------------------------------
#if SARJ_ALICI_SAYISI == 2
// İki göz: "ışın takibi". Gözler istasyonun yönünü (sol/sağ/ikisi), bölge kodları robotun eksene göre
// yanal konumunu verir. Robot eksenin solundaysa ışığı sol gözde tutacak kadar sağa açı vererek eksene
// yaklaşır; ortadayken ikisinde tutar. Orta ışın istasyona yaklaştıkça daraldığı için yanal hata da küçülür.
static void sarjAdimla(uint32_t t, float dt) {
  bool sol = sarjGoruyor(0, t), sag = sarjGoruyor(1, t), gor = sol || sag;
  if (sol && sag) sarjIkisiT = t;
  if (gor) sarjSonGorme = t;
  if (sol && !sag) sarjYon = -1; else if (sag && !sol) sarjYon = 1;   // ışık hangi tarafta kaldı
  uint32_t gecen = t - sarjAdimT;

  switch (sarjAdim) {
    case ADIM_ARA:                                   // yerinde dön, ışığı ara
      sarjDurum = SARJ_ARA; sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjYon;
      if (gor) { sarjFark = (float)sol - (float)sag; sarjDipte = false; sarjGec(ADIM_GIT); }
      else if (sarjDipte && gecen > sarjDonusMs(150))
        sarjGec(ADIM_GERI);                          // dipte ışığı kaybetti, dönemiyor olabilir: geri çekil
      else if (gecen > sarjDonusMs(400)) { sarjYon = -sarjYon; sarjGec(ADIM_ARA); }
      break;

    case ADIM_GIT: {
      sarjDurum = SARJ_YANAS;
      if (!gor) {
        sarjIleri = 0; sarjDonus = 0;
        sarjDipte = true; sarjGec(ADIM_KOR);         // ışık yeni kayboldu: büyük olasılıkla dipte, düz it
        break;
      }
      float e = (float)sol - (float)sag;             // +1 ışık solda, -1 sağda, 0 ikisinde
      float a = dt / SARJ_FILTRE_S; if (a > 1) a = 1;
      sarjFark += (e - sarjFark) * a;
      float hedef = SARJ_YANAL_KAZANC * sarjYanal(t) * SARJ_BOLGE_YONU;   // eksenin solundaysa ışık solda dursun
      float hata = sarjFark - hedef;
      sarjDonus = sarjSinirla(-SARJ_KP * hata);
      float m = fabsf(hata); if (m > 1) m = 1;
      sarjIleri = m > 0.8f ? 0.0f : 1.0f - 0.8f * m; // çok dönerken yavaşla, ışık iyice yandaysa yerinde dön
      if (gecen > SARJ_TAKILDI_MS) sarjGec(ADIM_GERI);
      break;
    }

    case ADIM_KOR:                                   // son birkaç cm: ışık görünmese de düz
      sarjIleri = 0.6f; sarjDonus = 0;
      if (gor) sarjGec(ADIM_GIT);
      else if (gecen > SARJ_KOR_MS) sarjGec(ADIM_GERI);
      break;

    case ADIM_GERI:                                  // olmadı: geri çekil, baştan dene
      sarjIleri = -1.0f; sarjDonus = 0;
      if (gecen > SARJ_GERI_MS) {
        sarjIleri = 0;
        if (++sarjDeneme > SARJ_DENEME_EN_COK) { sarjDurum = SARJ_HATA; break; }
        sarjSonGorme = 0; sarjFark = 0; sarjDipte = false;
        sarjGec(gor ? ADIM_GIT : ADIM_ARA);
      }
      break;

    default: sarjGec(ADIM_ARA); break;
  }
}
#else
static void sarjAdimla(uint32_t t, float) {
  bool gor = sarjGoruyor(0, t);
  uint32_t gecen = t - sarjAdimT;
  uint32_t sonGorme = sarjGoz[0].gorme;

  switch (sarjAdim) {
    case ADIM_ARA:                                   // dön, ışığı ara (sınır verilmişse gittikçe genişleyen tarama)
      sarjDurum = SARJ_ARA; sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjYon;
      if (gor) { sarjIlkGorme = sonGorme; sarjGec(ADIM_GENISLIK); }
      else if (sarjTaramaSinir && gecen > sarjTaramaSinir) {
        // Az önce görüyordu ama tarama bir yarım turu aştı: dipte, köşesi takılıyor olabilir -> geri çekil
        if (sarjTaramaSinir > sarjDonusMs(180) && sarjGoz[0].gordu && (uint32_t)(t - sonGorme) < 30000) sarjGec(ADIM_GERI);
        else { sarjYon = -sarjYon; sarjTaramaSinir *= 2; sarjGec(ADIM_ARA); }
      } else if (!sarjTaramaSinir && gecen > sarjDonusMs(400)) { sarjYon = -sarjYon; sarjGec(ADIM_ARA); }
      break;

    case ADIM_GENISLIK:                              // ışık kaybolana kadar aynı yöne dön -> genişliği ölç
      sarjDurum = SARJ_YANAS; sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjYon;
      if (!gor) {
        sarjDonSure = (sonGorme - sarjIlkGorme) / 2 + (t - sonGorme);
        sarjYon = -sarjYon; sarjGec(ADIM_ORTALA);
      } else if (gecen > 9000) sarjGec(ADIM_GIT);   // her yönden görüyor: boru yok/ışık sızıyor
      break;

    case ADIM_ORTALA: {                              // görülen aralığın ortasına dön
      sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjYon;
      if (gecen < sarjDonSure) break;
      sarjDonus = 0;
      // Tek göz kodları ancak tarama sırasında görür: yanal konum için tüm taramanın kodlarına bak.
      float z = sarjYanalPencere(t, SARJ_BOLGE_MS) * SARJ_BOLGE_YONU;   // ±1 tam yanda, ±0.5 orta ışın kenarı
      if (fabsf(z) >= 0.5f && sarjOfsetSay < SARJ_OFSET_EN_COK) {
        sarjOfsetYon = z > 0 ? 1 : -1; sarjOfsetDer = SARJ_OFSET_DER * fabsf(z);
        sarjOfsetSay++; sarjGec(ADIM_OFSET_DON);
      } else sarjGec(ADIM_GIT);
      break;
    }

    case ADIM_GIT:
      sarjIleri = 1.0f; sarjDonus = 0;
      if (gecen > SARJ_TAKILDI_MS) sarjGec(ADIM_GERI);
      else if (sarjOrtalama < SARJ_ORTALA_EN_COK) {
        if (gecen > 400 && !gor) { sarjTaramaSinir = 500; sarjGec(ADIM_ARA); }        // kaybetti: dar ara
        else if (gecen > SARJ_DUZ_MS) { sarjOrtalama++; sarjIleri = 0; sarjGec(ADIM_KENAR); }  // yeniden ortala
      } else if ((uint32_t)(t - sonGorme) > SARJ_KOR_MS) sarjGec(ADIM_GERI);
      break;

    case ADIM_KENAR:                                 // ışığı kaybedene kadar dön, sonra geri tara
      sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjYon;
      if (!gor) { sarjYon = -sarjYon; sarjTaramaSinir = 1500; sarjGec(ADIM_ARA); }
      else if (gecen > 9000) sarjGec(ADIM_GIT);
      break;

    case ADIM_OFSET_DON:
      sarjIleri = 0; sarjDonus = SARJ_ARA_DONUS * sarjOfsetYon;
      if (gecen >= sarjDonusMs(sarjOfsetDer)) sarjGec(ADIM_OFSET_GIT);
      break;

    case ADIM_OFSET_GIT:                             // tek göz sapınca ışığı görmez: süreyle git, sonra ara
      sarjIleri = 1.0f; sarjDonus = 0;
      if (gecen > SARJ_OFSET_MS * sarjOfsetDer / SARJ_OFSET_DER) {
        sarjYon = -sarjOfsetYon; sarjTaramaSinir = 1000; sarjOrtalama = 0;
        sarjGec(ADIM_ARA);
      }
      break;

    case ADIM_GERI:
      sarjIleri = -1.0f; sarjDonus = 0;
      if (gecen > SARJ_GERI_MS) {
        sarjIleri = 0;
        if (++sarjDeneme > SARJ_DENEME_EN_COK) { sarjDurum = SARJ_HATA; break; }
        sarjOfsetSay = 0; sarjOrtalama = SARJ_ORTALA_EN_COK - 1; sarjTaramaSinir = 800;
        sarjGec(gor ? ADIM_KENAR : ADIM_ARA);
      }
      break;

    default: sarjGec(ADIM_ARA); break;
  }
}
#endif

// ---- Ana güncelleme ---------------------------------------------------------------------------------------
void sarjGuncelle() {
  uint32_t t = millis();
  float dt = sarjSonT ? (t - sarjSonT) / 1000.0f : 0;
  sarjSonT = t;
  for (int i = 0; i < SARJ_ALICI_SAYISI; i++) sarjCoz(sarjGoz[i], t);

  if ((uint32_t)(t - sarjVoltT) >= 10) {
    sarjVoltT = t;
    sarjVolt = analogReadMilliVolts(SARJ_PIN_VOLT) * SARJ_BOLUCU / 1000.0f;
    sarjTemasHam = sarjVolt > SARJ_ESIK_V;
  }
  if (sarjTemasHam != sarjTemas) {                   // zıplamaya karşı süzgeç
    if (!sarjDegisimT) sarjDegisimT = t ? t : 1;
    if ((uint32_t)(t - sarjDegisimT) >= (sarjTemasHam ? SARJ_TEMAS_MS : SARJ_KOPMA_MS)) {
      sarjTemas = sarjTemasHam; sarjDegisimT = 0;
    }
  } else sarjDegisimT = 0;

  bool sarjTemasOnce = sarjTemasEski; sarjTemasEski = sarjTemas;
  switch (sarjDurum) {
    case SARJ_TAMAM:                                 // istasyonda: dur, kararlı olunca motorları durdur
      sarjIleri = sarjDonus = 0;
      sarjMotorDur = (uint32_t)(t - sarjTamamT) >= SARJ_SABIT_MS;
      if (!sarjTemas) {
        sarjMotorDur = false;                        // denge hemen geri
        if (sarjOtonom && (uint32_t)(t - sarjTamamT) < SARJ_OTURMA_MS) {
          sarjDurum = SARJ_YANAS; sarjGec(ADIM_KOR); // oturamadı (sekti/kaydı): yavaşça itip yeniden otur
        } else sarjDurum = SARJ_KOPTU;               // oturmuştu: elle/eldivenle çekildi
      }
      return;
    case SARJ_KOPTU:                                 // yerinde dengede bekle; geri konunca tekrar istasyonda
      sarjIleri = sarjDonus = 0; sarjMotorDur = false;
      if (sarjTemas) { sarjDurum = SARJ_TAMAM; sarjTamamT = t; sarjOtonom = false; }
      return;
    case SARJ_BOS:
    case SARJ_HATA:
      sarjIleri = sarjDonus = 0; sarjMotorDur = false;
      // Yalnız temas YENİ başladığında yakala: istasyondayken sarjIptal() ile ayrılmak isteyen robotu tutma.
      if (SARJ_TEMASTA_YAKALA && sarjTemas && !sarjTemasOnce) { sarjDurum = SARJ_TAMAM; sarjTamamT = t; sarjOtonom = false; }
      return;
    default: break;                                  // ARA / YANAS
  }

  if (sarjTemas) { sarjDurum = SARJ_TAMAM; sarjTamamT = t; sarjOtonom = true; sarjIleri = sarjDonus = 0; return; }
  if (sarjTemasHam) { sarjIleri = sarjDonus = 0; return; }           // değdi, onay bekleniyor
  if ((uint32_t)(t - sarjT0) > SARJ_SURE_MS) { sarjDurum = SARJ_HATA; sarjIleri = sarjDonus = 0; return; }
  sarjAdimla(t, dt);
}
