/* Test vektörü testi (ROADMAP §3.2). Derle: gcc -std=c99 -Wall -Wextra -Werror -I.. test_protocol.c */
#include <stdio.h>
#include <string.h>
#include "../protocol.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #c); fails++; } } while (0)

static const uint8_t VEC[MDP_TELEMETRY_LEN] = {
    0x02, 0x01, 0x02, 0x01, 0x40, 0xe2, 0x01, 0x00, 0xbb, 0xfe,
    0x2c, 0x03, 0x18, 0x2e, 0x48, 0x63, 0x03, 0x05, 0x68, 0x00 };

int main(void)
{
    mdp_telemetry_t t;
    uint8_t buf[MDP_TELEMETRY_LEN];

    /* çözme */
    CHECK(mdp_telemetry_decode(VEC, sizeof VEC, &t) == 0);
    CHECK(t.ver == 2 && t.type == MDP_PKT_PERIODIC && t.seq == 0x0102);
    CHECK(t.t_robot_ms == 123456);
    CHECK(t.tilt_cdeg == -325 && t.tilt_peak_cdeg == 812);
    CHECK(t.batt_mv == 11800 && t.batt_pct == 72);
    CHECK(t.flags == 0x63);
    CHECK((t.flags & MDP_FLAG_CHG) && (t.flags & MDP_FLAG_MOTORS_ON) && (t.flags & MDP_FLAG_DOCK_5V) && (t.flags & MDP_FLAG_GLOVE_LINK));
    CHECK(!(t.flags & MDP_FLAG_TIP_CUTOFF));
    CHECK(t.mode == MDP_MODE_DOCKED && t.fault == MDP_FAULT_NONE);
    CHECK(t.last_cmd == MDP_CMD_STOP && t.odom_cm == 104);

    /* kodlama -> aynı baytlar */
    mdp_telemetry_encode(&t, buf);
    CHECK(memcmp(buf, VEC, sizeof VEC) == 0);

    /* hatalı girişler */
    CHECK(mdp_telemetry_decode(VEC, 19, &t) == -1);
    memcpy(buf, VEC, sizeof VEC); buf[0] = 1;
    CHECK(mdp_telemetry_decode(buf, sizeof buf, &t) == -2);

    /* mod + arıza nibble'ları */
    mdp_telemetry_decode(VEC, sizeof VEC, &t);
    t.mode = MDP_MODE_DOCKING; t.fault = MDP_FAULT_GLOVE_LOST;
    mdp_telemetry_encode(&t, buf);
    CHECK(buf[16] == 0x42);

    /* komut paketi */
    {
        mdp_command_t c = { PROTO_VER, 0xBEEF, MDP_CMD_LEFT }, d;
        uint8_t cb[MDP_COMMAND_LEN];
        const uint8_t expect[MDP_COMMAND_LEN] = { 0xA5, 0x02, 0xEF, 0xBE, 0x03 };
        mdp_command_encode(&c, cb);
        CHECK(memcmp(cb, expect, sizeof cb) == 0);
        CHECK(mdp_command_decode(cb, sizeof cb, &d) == 0 && d.seq == 0xBEEF && d.cmd == MDP_CMD_LEFT);
        cb[0] = 0x00; CHECK(mdp_command_decode(cb, sizeof cb, &d) == -2);
        cb[0] = 0xA5; cb[4] = 7; CHECK(mdp_command_decode(cb, sizeof cb, &d) == -3);
    }

    if (fails == 0) printf("protocol.h: tum testler gecti\n");
    return fails ? 1 : 0;
}
