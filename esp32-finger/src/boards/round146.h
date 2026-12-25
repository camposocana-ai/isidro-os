// iosayudante board: 1.46" round ESP32-S3 touch board (412x412 IPS), the Waveshare ESP32-S3-Touch-LCD-1.46 design
// that the AliExpress/Temu boards copy. EVERY pin of the pet lives here: a clone with other pins is a one-file change.
// Source: Waveshare docs (docs.waveshare.com/ESP32-S3-Touch-LCD-1.46, internal connection table) and their Arduino demo
// (github.com/waveshareteam/ESP32-S3-Touch-LCD-1.46, examples/arduino/examples/LVGL_Arduino), read Dec 20 2026.
// Marked VERIFY: not in Waveshare's table, taken from their demo code only; check on the first real board.
#pragma once

// ---- display: SPD2010 over QSPI (4 data lines) ----
#define PET_LCD_W        412
#define PET_LCD_H        412
#define PET_LCD_CS       21
#define PET_LCD_SCK      40
#define PET_LCD_D0       46
#define PET_LCD_D1       45
#define PET_LCD_D2       42
#define PET_LCD_D3       41
#define PET_LCD_TE       18      // tearing-effect line from the panel (the pet waits for it before each frame)
#define PET_LCD_BL       5       // backlight, PWM
#define PET_LCD_SPI_HZ   (40 * 1000 * 1000)   // Waveshare uses 40 MHz; 80 MHz may work, try only on a real board
#define PET_LCD_RST_EXIO 2       // panel reset is on the I/O expander, pin EXIO2

// ---- shared I2C bus: touch (SPD2010 0x53), motion sensor (QMI8658 0x6B), clock (PCF85063 0x51), expander (TCA9554 0x20)
#define PET_I2C_SDA      11
#define PET_I2C_SCL      10
#define PET_I2C_HZ       400000
#define PET_TP_ADDR      0x53
#define PET_TP_INT       4       // touch interrupt (active low)
#define PET_TP_RST_EXIO  1       // touch reset on the expander, pin EXIO1
#define PET_IMU_ADDR     0x6B
#define PET_RTC_ADDR     0x51
#define PET_EXIO_ADDR    0x20

// ---- speaker: PCM5101 I2S DAC + amplifier ----
#define PET_I2S_BCK      48
#define PET_I2S_WS       38
#define PET_I2S_DOUT     47
#define PET_AUDIO_RATE   22050

// ---- power ----
#define PET_BAT_ADC      8       // VERIFY: battery voltage through a 1:3 divider (demo: mV * 3 / 0.990476)
#define PET_BAT_SCALE    (3.0f / 0.990476f)
#define PET_PWR_KEY      6       // VERIFY: PWR button, reads LOW while pressed
#define PET_PWR_LATCH    7       // VERIFY: drive HIGH to keep the board on when it runs from the battery
#define PET_BOOT_KEY     0       // BOOT button (usb_main.cpp uses it too: demo drag, hold at power-on = forget Wi-Fi)

// ---- how the board sits in the hand: which motion-sensor axis is screen-right / screen-down (VERIFY on a board) ----
#define PET_IMU_X_SIGN   (-1)    // screen x = PET_IMU_X_SIGN * sensor Y
#define PET_IMU_Y_SIGN   (-1)    // screen y = PET_IMU_Y_SIGN * sensor X
#define PET_IMU_SWAP_XY  1

// ---- local time for the clock and night-time sleep (POSIX TZ). Default: US Central. ----
#ifndef PET_TZ
#define PET_TZ "CST6CDT,M3.2.0,M11.1.0"
#endif
