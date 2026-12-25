/*
 * robot_dock.ino — sarj_yanasma.h için TEZGÂH TEST ARACI (motor SÜRMEZ).
 *
 * Robotun ESP32'sine yükleyin (ya da aynı pinlere IR alıcı + voltaj bölücü bağlı ayrı bir ESP32'ye).
 * Seri Monitör 115200. Her 200 ms'de bir satır:
 *   durum, sol/sağ göz istasyonu görüyor mu, son darbe kodları, bölge, temas voltajı,
 *   algoritmanın vereceği ileri/dönüş komutu, motorlar dursun mu, telemetri bayrakları.
 * Komutlar:  b = sarjBaslat()   i = sarjIptal()
 *
 * Kontrol listesi (robot tekerlekleri havada ya da robot elde):
 *   1) İstasyonun tam karşısında, 30 cm: iki göz de "1", bölge ORTA.
 *   2) İstasyona önden bakarken SOLUNDA dur: bölge SOL. Sağında: SAG. Ters ise SARJ_BOLGE_YONU -1.
 *   3) Robotu istasyon sağda kalacak şekilde çevir: yalnız sağ göz "1" olmalı (perde çalışıyor).
 *      'b' ile başlat: dönüş komutu + (sağ) olmalı. Ters ise gözlerin pinleri ya da yerleri ters.
 *   4) Pirinçleri istasyona değdir: volt ≈ 29, durum TAMAM, ~0.3 s sonra motorDur=1, bayrak DOCK_5V|CHG.
 *   5) Geri çek: ≤0.1 s'de motorDur=0, durum KOPTU. Geri değdir: TAMAM.
 */
#include <protocol.h>

// Pinler / alıcı sayısı farklıysa include'dan önce değiştirin:
// #define SARJ_ALICI_SAYISI 1
// #define SARJ_PIN_SOL 32
// #define SARJ_PIN_SAG 33
// #define SARJ_PIN_VOLT 34
#include "sarj_yanasma.h"

void setup()
{
    Serial.begin(115200);
    sarjKur();
    Serial.printf("\nMDP sarj yanasma tezgah testi, %d IR alici, PROTO_VER=%d\n", SARJ_ALICI_SAYISI, PROTO_VER);
    Serial.println("Komutlar: b = baslat, i = iptal");
}

void loop()
{
    while (Serial.available()) {
        int c = Serial.read();
        if (c == 'b') { sarjBaslat(); Serial.println(">> sarjBaslat"); }
        else if (c == 'i') { sarjIptal(); Serial.println(">> sarjIptal"); }
    }

    sarjGuncelle();

    static uint32_t yazT = 0;
    uint32_t t = millis();
    if (t - yazT < 200) return;
    yazT = t;

    auto kodYas = [&](int k) -> long { return sarjKodVar[k] ? (long)(t - sarjKodT[k]) : -1; };
    uint8_t f = sarjBayraklar();
    Serial.printf("%-5s goz=%d%d  kod(ms once) orta=%ld sag=%ld sol=%ld  bolge=%-4s  volt=%5.1f  "
                  "ileri=%+.2f donus=%+.2f motorDur=%d  bayrak=%s%s  mod=%d hata=%d\n",
                  sarjDurumAdi(),
                  sarjGoruyor(0, t), SARJ_ALICI_SAYISI == 2 ? sarjGoruyor(SARJ_ALICI_SAYISI - 1, t) : 0,
                  kodYas(KOD_ORTA), kodYas(KOD_SAG), kodYas(KOD_SOL), sarjBolgeAdi(), sarjVolt,
                  sarjIleri, sarjDonus, sarjMotorlarDursun(),
                  (f & MDP_FLAG_DOCK_5V) ? "DOCK_5V " : "", (f & MDP_FLAG_CHG) ? "CHG" : "",
                  sarjMod(MDP_MODE_BALANCE), sarjHata());
}
