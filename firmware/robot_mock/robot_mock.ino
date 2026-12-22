/*
 * robot_mock.ino — Robot ESP32'si için SAHTE telemetri firmware'i (ROADMAP §3.4)
 *
 * Gerçek robot kodu hazır olana kadar iOS uygulamasını ve nRF Connect'i beslemek için.
 * Aynı protocol.h kullanılır; gerçek firmware'de yalnız değer kaynağı (IMU, CHG pini...) değişir.
 *
 * Kurulum (Arduino IDE):
 *   - Kart: "ESP32 Dev Module", **esp32 core 3.3.13** (Kart Yöneticisi'nde bu sürümü seç).
 *     Core 4.x BLE API'sini değiştirdi (BLEDevice.h yok) -> bu kod 4.x ile DERLENMEZ.
 *     Ekipteki tüm ESP32 firmware'leri aynı core sürümüyle derlenmeli (şartname §4.1).
 *   - protocol/ klasörünü Arduino/libraries/MDPProtocol olarak kopyala (veya sembolik bağla)
 * Kurulum (arduino-cli):
 *   arduino-cli core install esp32:esp32@3.3.13
 *   arduino-cli compile --fqbn esp32:esp32:esp32 --library ../../protocol .
 *
 * Kullanım (Seri Monitör 115200):
 *   0..6  senaryo seç   r  senaryoyu baştan başlat   ?  yardım
 *   BOOT butonu (GPIO0) sonraki senaryoya geçer.
 *   Her paket seri porta hex olarak da basılır -> nRF Connect'teki baytlarla karşılaştır.
 */
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <esp_mac.h>     // esp_read_mac (core 3.x / IDF 5)
#include <esp_random.h>  // esp_random
#include <protocol.h>

static const int MOCK_BUTTON_PIN = 0;
static const uint32_t MOCK_STEP_MS = 50;

enum Scenario { SC_STATIC = 0, SC_PUSH, SC_TIPOVER, SC_GUIDANCE, SC_DOCK, SC_PULLAWAY, SC_SILENCE, SC_COUNT };
static const char *SC_NAMES[SC_COUNT] = {
    "staticBalance", "pushRecovery", "tipOver", "guidance", "dockAndCharge", "pullAway", "silence3s" };

struct MockState {
    float tilt_deg;
    uint8_t flags, mode, fault, last_cmd;
    uint16_t batt_mv;
    uint8_t batt_pct;
    int16_t odom_cm;
};

static BLECharacteristic *telemetryChar = nullptr;
static bool clientConnected = false;
static Scenario scenario = SC_STATIC;
static uint32_t scenarioStartMs = 0, lastStepMs = 0, nextPeriodicMs = 0;
static uint16_t seq = 0;
static int16_t peakCdeg = 0;
static int lastChargeBits = -1, lastModeFault = -1;

static float mockNoise() { return (float)((int32_t)(esp_random() % 2001) - 1000) / 1000.0f; }

/* Swift'teki FakeScenario.state(at:) ile aynı davranış. false = susuyor. */
static bool scenarioState(float t, MockState &s)
{
    s.tilt_deg = mockNoise() * 0.5f;
    s.flags = MDP_FLAG_MOTORS_ON | MDP_FLAG_GLOVE_LINK;
    s.mode = MDP_MODE_BALANCE; s.fault = MDP_FAULT_NONE; s.last_cmd = MDP_CMD_NONE;
    s.batt_mv = 11800; s.batt_pct = 72; s.odom_cm = 0;

    switch (scenario) {
    case SC_STATIC: return true;
    case SC_PUSH:
        if (t >= 10 && t < 14) s.tilt_deg = 10.0f * expf(-(t - 10) / 0.8f) + mockNoise() * 0.3f;
        return true;
    case SC_TIPOVER:
        if (t >= 5) {
            s.tilt_deg = fminf(80.0f, 5.0f + (t - 5) * 60.0f);
            if (s.tilt_deg >= 30) {
                s.flags = MDP_FLAG_TIP_CUTOFF | MDP_FLAG_GLOVE_LINK;
                s.mode = MDP_MODE_STOPPED; s.fault = MDP_FAULT_TILT_CUTOFF;
            }
        }
        return true;
    case SC_GUIDANCE:
        if (t >= 2 && t < 6) { s.last_cmd = MDP_CMD_FORWARD; s.tilt_deg = 3 + mockNoise() * 0.4f; s.odom_cm = (int16_t)lroundf((t - 2) * 25); }
        else if (t >= 6) { s.last_cmd = MDP_CMD_STOP; s.odom_cm = 100; }
        return true;
    case SC_DOCK:
        s.mode = t < 8 ? MDP_MODE_DOCKING : MDP_MODE_DOCKED;
        s.last_cmd = MDP_CMD_DOCK;
        if (t >= 8) { s.flags |= MDP_FLAG_DOCK_5V; s.tilt_deg = 4 + mockNoise() * 0.1f; }
        if (t >= 10) { s.flags |= MDP_FLAG_CHG; s.flags &= ~MDP_FLAG_MOTORS_ON; }
        return true;
    case SC_PULLAWAY:
        if (t < 10 || t >= 16) {
            s.mode = MDP_MODE_DOCKED;
            s.flags = MDP_FLAG_DOCK_5V | MDP_FLAG_CHG | MDP_FLAG_GLOVE_LINK;
            s.tilt_deg = 4 + mockNoise() * 0.1f;
        }
        return true;
    case SC_SILENCE:
        return !(t >= 5 && t < 8);
    default: return true;
    }
}

static void startScenario(Scenario s)
{
    scenario = s;
    scenarioStartMs = lastStepMs = millis();
    nextPeriodicMs = scenarioStartMs;
    peakCdeg = 0; lastChargeBits = -1; lastModeFault = -1;
    Serial.printf("\n>> Senaryo %d: %s\n", (int)s, SC_NAMES[s]);
}

static void sendPacket(uint8_t type, uint32_t nowMs, const MockState &s)
{
    mdp_telemetry_t t;
    t.ver = PROTO_VER; t.type = type; t.seq = seq++;
    t.t_robot_ms = nowMs;
    t.tilt_cdeg = (int16_t)lroundf(s.tilt_deg * 100);
    t.tilt_peak_cdeg = peakCdeg;
    t.batt_mv = s.batt_mv; t.batt_pct = s.batt_pct; t.flags = s.flags;
    t.mode = s.mode; t.fault = s.fault; t.last_cmd = s.last_cmd; t.odom_cm = s.odom_cm;
    peakCdeg = 0;

    uint8_t buf[MDP_TELEMETRY_LEN];
    mdp_telemetry_encode(&t, buf);
    if (clientConnected) { telemetryChar->setValue(buf, sizeof buf); telemetryChar->notify(); }

    Serial.printf("[%s] t=%lu ", type == MDP_PKT_PERIODIC ? "PER" : type == MDP_PKT_CHARGE_EVENT ? "CHG" : "MOD", (unsigned long)nowMs);
    for (size_t i = 0; i < sizeof buf; i++) Serial.printf("%02x ", buf[i]);
    Serial.printf("| tilt=%.2f chg=%d dock=%d %s\n", s.tilt_deg, !!(s.flags & MDP_FLAG_CHG), !!(s.flags & MDP_FLAG_DOCK_5V),
                  clientConnected ? "" : "(baglanti yok)");
}

class ServerCallbacks : public BLEServerCallbacks {
    void onConnect(BLEServer *) override { clientConnected = true; Serial.println("** Telefon baglandi"); }
    void onDisconnect(BLEServer *) override {
        clientConnected = false;
        Serial.println("** Baglanti koptu, yeniden reklam");
        BLEDevice::startAdvertising();   // hemen tekrar görünür ol (yeniden bağlanma ≤1.5 s hedefi)
    }
};

static void setupBle()
{
    uint8_t mac[6];
    esp_read_mac(mac, ESP_MAC_BT);
    char name[24];
    snprintf(name, sizeof name, "%s%02X%02X", MDP_BLE_NAME_PREFIX, mac[4], mac[5]);

    BLEDevice::init(name);
    BLEServer *server = BLEDevice::createServer();
    server->setCallbacks(new ServerCallbacks());
    BLEService *svc = server->createService(MDP_BLE_SERVICE_UUID);
    telemetryChar = svc->createCharacteristic(MDP_BLE_TELEMETRY_UUID, BLECharacteristic::PROPERTY_NOTIFY | BLECharacteristic::PROPERTY_READ);
    telemetryChar->addDescriptor(new BLE2902());
    svc->start();

    // Reklam paketi: servis UUID'si (uygulama bununla tarar). Tarama yanıtı: ad. (31 bayt sınırı)
    BLEAdvertising *adv = BLEDevice::getAdvertising();
    BLEAdvertisementData advData, scanData;
    advData.setFlags(0x06);
    advData.setCompleteServices(BLEUUID(MDP_BLE_SERVICE_UUID));
    scanData.setName(name);
    adv->setAdvertisementData(advData);
    adv->setScanResponseData(scanData);
    adv->setMinInterval(0x20);   // 20 ms — hızlı keşif/yeniden bağlanma
    adv->setMaxInterval(0x40);   // 40 ms
    BLEDevice::startAdvertising();
    Serial.printf("BLE reklam basladi: %s\n", name);
}

static void printHelp()
{
    Serial.println("Komutlar: 0..6 senaryo | r yeniden baslat | ? yardim");
    for (int i = 0; i < SC_COUNT; i++) Serial.printf("  %d = %s\n", i, SC_NAMES[i]);
}

void setup()
{
    Serial.begin(115200);
    pinMode(MOCK_BUTTON_PIN, INPUT_PULLUP);
    Serial.printf("\nMDP robot MOCK firmware, PROTO_VER=%d\n", PROTO_VER);
    setupBle();
    printHelp();
    startScenario(SC_STATIC);
}

void loop()
{
    while (Serial.available()) {
        int c = Serial.read();
        if (c >= '0' && c < '0' + SC_COUNT) startScenario((Scenario)(c - '0'));
        else if (c == 'r') startScenario(scenario);
        else if (c == '?') printHelp();
    }
    static bool lastBtn = true;
    bool btn = digitalRead(MOCK_BUTTON_PIN);
    if (lastBtn && !btn) startScenario((Scenario)((scenario + 1) % SC_COUNT));
    lastBtn = btn;

    uint32_t now = millis();
    if (now - lastStepMs < MOCK_STEP_MS) return;
    lastStepMs = now;

    MockState s;
    float t = (now - scenarioStartMs) / 1000.0f;
    bool alive = scenarioState(t, s);
    if (!alive) {
        if ((int32_t)(now - nextPeriodicMs) >= 0) nextPeriodicMs += MDP_TELEMETRY_PERIOD_MS;
        return;
    }
    int16_t cdeg = (int16_t)lroundf(s.tilt_deg * 100);
    if (abs(cdeg) > abs(peakCdeg)) peakCdeg = cdeg;

    int chargeBits = s.flags & (MDP_FLAG_CHG | MDP_FLAG_DOCK_5V);
    int modeFault = (s.mode & 0x0F) | ((s.fault & 0x0F) << 4);
    uint8_t type = 0;
    if (lastChargeBits >= 0 && chargeBits != lastChargeBits) type = MDP_PKT_CHARGE_EVENT;
    else if (lastModeFault >= 0 && modeFault != lastModeFault) type = MDP_PKT_MODE_EVENT;
    bool periodicDue = (int32_t)(now - nextPeriodicMs) >= 0;
    if (!type && periodicDue) type = MDP_PKT_PERIODIC;
    if (periodicDue) nextPeriodicMs += MDP_TELEMETRY_PERIOD_MS;
    lastChargeBits = chargeBits;
    lastModeFault = modeFault;

    if (type) sendPacket(type, now, s);
}
