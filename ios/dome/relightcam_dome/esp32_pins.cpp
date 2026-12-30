// Lets Adafruit NeoPixel link on the Arduino Nano ESP32 with the default pin numbering ("By Arduino pin").
// The library's ESP32 code is C and looks for a C function digitalPinToGPIONumber(), but the board package
// (checked with 3.3.13) only has the C++ one. Weak, so it steps aside when the package gets its own.
#include <Arduino.h>

#if defined(ARDUINO_ARCH_ESP32) && defined(BOARD_HAS_PIN_REMAP) && !defined(BOARD_USES_HW_GPIO_NUMBERS)
extern "C" int8_t neoPixelPin(int8_t pin) __asm__("digitalPinToGPIONumber") __attribute__((weak, used));
extern "C" int8_t neoPixelPin(int8_t pin) { return digitalPinToGPIONumber(pin); }
#endif
