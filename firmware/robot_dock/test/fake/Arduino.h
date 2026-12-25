// Bilgisayarda test için en küçük sahte Arduino/ESP32 ortamı (yalnız sarj_yanasma.h'nin kullandıkları).
#pragma once
#include <cstdint>
#include <cmath>
#include <cstdlib>

#define IRAM_ATTR
#define INPUT_PULLUP 2
#define FALLING 2
#define LOW 0
#define HIGH 1
typedef int portMUX_TYPE;
#define portMUX_INITIALIZER_UNLOCKED 0
#define portENTER_CRITICAL(m) (void)(m)
#define portEXIT_CRITICAL(m) (void)(m)
#define portENTER_CRITICAL_ISR(m) (void)(m)
#define portEXIT_CRITICAL_ISR(m) (void)(m)

namespace fake {
inline uint64_t now_us = 0;
inline void (*isr[40])() = {};
inline uint32_t adc_mv[40] = {};
inline int pin_level[40] = {};
}
inline uint32_t micros() { return (uint32_t)fake::now_us; }
inline uint32_t millis() { return (uint32_t)(fake::now_us / 1000); }
inline void pinMode(int, int) {}
inline int digitalPinToInterrupt(int p) { return p; }
inline void attachInterrupt(int p, void (*f)(), int) { fake::isr[p] = f; }
inline int digitalRead(int p) { return fake::pin_level[p]; }
inline uint32_t analogReadMilliVolts(int p) { return fake::adc_mv[p]; }

#include <cstdio>
#include <cstdarg>
struct FakeSerial {
  void begin(int) {}
  int available() { return 0; }
  int read() { return -1; }
  void println(const char *s) { std::puts(s); }
  int printf(const char *f, ...) { va_list a; va_start(a, f); int n = std::vprintf(f, a); va_end(a); return n; }
};
inline FakeSerial Serial;
