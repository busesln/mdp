/*
 * protocol.h — MDP Hasta Asistan Robotu ortak protokolü (TEK KAYNAK)
 *
 * Kullanan taraflar:
 *   - Robot ESP32 firmware'i   (TELEMETRY üretir, COMMAND çözer)
 *   - Eldiven ESP32 firmware'i (COMMAND üretir)
 *   - iOS uygulaması           (Engine/Sources/MDPEngine/Protocol.swift — bu dosyanın birebir karşılığı)
 *
 * KURAL: Bu dosya değişirse Protocol.swift AYNI COMMIT'te değişir, PROTO_VER artar ve
 *        protocol/test/test_protocol.c ile Swift testleri test vektörünü geçmelidir.
 *
 * Tüm çok baytlı alanlar LITTLE-ENDIAN. Kodlama/çözme bayt bayt yapılır (struct
 * packing/endianness'e güvenilmez), böylece derleyiciden bağımsızdır.
 */
#ifndef MDP_PROTOCOL_H
#define MDP_PROTOCOL_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PROTO_VER 2

/* ---------------- BLE (Robot -> Telefon) ---------------- */
#define MDP_BLE_SERVICE_UUID    "b3a1f000-6c2e-4d1a-9f3e-2a7c5d0e1b40"
#define MDP_BLE_TELEMETRY_UUID  "b3a1f001-6c2e-4d1a-9f3e-2a7c5d0e1b40"  /* Notify */
#define MDP_BLE_NAME_PREFIX     "MDP-ROBOT-"   /* + son 2 MAC baytı hex, örn. MDP-ROBOT-3FA2 */
#define MDP_TELEMETRY_PERIOD_MS 1000           /* 1 Hz periyodik + olay paketleri */

#define MDP_TELEMETRY_LEN 20

/* type */
#define MDP_PKT_PERIODIC     1
#define MDP_PKT_CHARGE_EVENT 2   /* chg veya dock_5v değişti */
#define MDP_PKT_MODE_EVENT   3   /* mod veya arıza değişti */

/* flags bitleri */
#define MDP_FLAG_CHG         (1u << 0)  /* şarj devresinin CHG/STAT çıkışı aktif */
#define MDP_FLAG_MOTORS_ON   (1u << 1)
#define MDP_FLAG_TIP_CUTOFF  (1u << 2)  /* devrilme kesmesi */
#define MDP_FLAG_DOCK_5V     (1u << 5)  /* istasyondan enerji geliyor */
#define MDP_FLAG_GLOVE_LINK  (1u << 6)  /* eldiven bağlı (son 0.5 s'de paket var) */

/* mode_fault alt 4 bit: mod */
#define MDP_MODE_BOOT      0
#define MDP_MODE_BALANCE   1
#define MDP_MODE_DOCKING   2
#define MDP_MODE_DOCKED    3
#define MDP_MODE_STOPPED   4

/* mode_fault üst 4 bit: arıza */
#define MDP_FAULT_NONE        0
#define MDP_FAULT_IR_NOT_FOUND 1
#define MDP_FAULT_BATT_LOW    2
#define MDP_FAULT_TILT_CUTOFF 3
#define MDP_FAULT_GLOVE_LOST  4

#define MDP_BATT_PCT_UNKNOWN 255

typedef struct {
    uint8_t  ver;            /* PROTO_VER */
    uint8_t  type;           /* MDP_PKT_* */
    uint16_t seq;            /* her pakette +1 */
    uint32_t t_robot_ms;     /* robot saati; olay paketinde olayın anı */
    int16_t  tilt_cdeg;      /* eğim x100, + = ileri */
    int16_t  tilt_peak_cdeg; /* son paketten beri mutlak değerce en büyük eğim (işaretli) */
    uint16_t batt_mv;
    uint8_t  batt_pct;       /* 255 = bilinmiyor */
    uint8_t  flags;          /* MDP_FLAG_* */
    uint8_t  mode;           /* MDP_MODE_*  (0..15) */
    uint8_t  fault;          /* MDP_FAULT_* (0..15) */
    uint8_t  last_cmd;       /* MDP_CMD_* */
    int16_t  odom_cm;        /* yalnız rapor çapraz kontrolü */
} mdp_telemetry_t;

/* ---------------- ESP-NOW (Eldiven -> Robot) ---------------- */
#define MDP_ESPNOW_CHANNEL 1
#define MDP_CMD_MAGIC      0xA5
#define MDP_COMMAND_LEN    5
#define MDP_GLOVE_HEARTBEAT_MS 100   /* komut yokken cmd=0 */
#define MDP_GLOVE_TIMEOUT_MS   500   /* robot bu süre paket almazsa durur + FAULT_GLOVE_LOST */
/* Robot yalnız bu MAC'ten gelen komutu kabul eder. EHM eldiven ESP32'sinin gerçek MAC'ini yazar. */
#define MDP_GLOVE_MAC { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }

#define MDP_CMD_NONE     0
#define MDP_CMD_FORWARD  1
#define MDP_CMD_BACKWARD 2
#define MDP_CMD_LEFT     3
#define MDP_CMD_RIGHT    4
#define MDP_CMD_STOP     5
#define MDP_CMD_DOCK     6

typedef struct {
    uint8_t  ver;
    uint16_t seq;
    uint8_t  cmd;
} mdp_command_t;

/* ---------------- Kodlama / çözme ---------------- */
static inline void mdp__put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static inline void mdp__put32(uint8_t *p, uint32_t v) { mdp__put16(p, (uint16_t)v); mdp__put16(p + 2, (uint16_t)(v >> 16)); }
static inline uint16_t mdp__get16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline uint32_t mdp__get32(const uint8_t *p) { return (uint32_t)mdp__get16(p) | ((uint32_t)mdp__get16(p + 2) << 16); }

/* out en az MDP_TELEMETRY_LEN bayt olmalı. */
static inline void mdp_telemetry_encode(const mdp_telemetry_t *t, uint8_t *out)
{
    out[0] = t->ver;
    out[1] = t->type;
    mdp__put16(out + 2, t->seq);
    mdp__put32(out + 4, t->t_robot_ms);
    mdp__put16(out + 8, (uint16_t)t->tilt_cdeg);
    mdp__put16(out + 10, (uint16_t)t->tilt_peak_cdeg);
    mdp__put16(out + 12, t->batt_mv);
    out[14] = t->batt_pct;
    out[15] = t->flags;
    out[16] = (uint8_t)((t->mode & 0x0F) | ((t->fault & 0x0F) << 4));
    out[17] = t->last_cmd;
    mdp__put16(out + 18, (uint16_t)t->odom_cm);
}

/* 0 = başarılı; -1 = uzunluk yanlış; -2 = sürüm uyuşmuyor. */
static inline int mdp_telemetry_decode(const uint8_t *in, size_t len, mdp_telemetry_t *t)
{
    if (len != MDP_TELEMETRY_LEN) return -1;
    if (in[0] != PROTO_VER) return -2;
    t->ver = in[0];
    t->type = in[1];
    t->seq = mdp__get16(in + 2);
    t->t_robot_ms = mdp__get32(in + 4);
    t->tilt_cdeg = (int16_t)mdp__get16(in + 8);
    t->tilt_peak_cdeg = (int16_t)mdp__get16(in + 10);
    t->batt_mv = mdp__get16(in + 12);
    t->batt_pct = in[14];
    t->flags = in[15];
    t->mode = in[16] & 0x0F;
    t->fault = (in[16] >> 4) & 0x0F;
    t->last_cmd = in[17];
    t->odom_cm = (int16_t)mdp__get16(in + 18);
    return 0;
}

/* out en az MDP_COMMAND_LEN bayt olmalı. */
static inline void mdp_command_encode(const mdp_command_t *c, uint8_t *out)
{
    out[0] = MDP_CMD_MAGIC;
    out[1] = c->ver;
    mdp__put16(out + 2, c->seq);
    out[4] = c->cmd;
}

/* 0 = başarılı; -1 = uzunluk; -2 = magic/sürüm; -3 = bilinmeyen komut. */
static inline int mdp_command_decode(const uint8_t *in, size_t len, mdp_command_t *c)
{
    if (len != MDP_COMMAND_LEN) return -1;
    if (in[0] != MDP_CMD_MAGIC || in[1] != PROTO_VER) return -2;
    if (in[4] > MDP_CMD_DOCK) return -3;
    c->ver = in[1];
    c->seq = mdp__get16(in + 2);
    c->cmd = in[4];
    return 0;
}

#ifdef __cplusplus
}
#endif

#endif /* MDP_PROTOCOL_H */
