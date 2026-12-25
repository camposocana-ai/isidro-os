// iosayudante board: 1.8" AMOLED ESP32-S3 touch board (368x448), the Waveshare ESP32-S3-Touch-AMOLED-1.8 design, in
// the revision with a CO5300 panel and a CST816 touch chip (the first revision had SH8601 + FT3168: not driven here).
// EVERY pin of the pet lives here. Built with -DPET_BOARD_AMOLED18 (platformio.ini env "iosayudante_amoled18").
// Source: Waveshare's examples (github.com/waveshareteam/ESP32-S3-Touch-AMOLED-1.8: arduino-v2 pin_config.h,
// esp-idf 13_display_colorbar and the board_variant component), read Dec 23 2026, and the board's own factory boot
// log ("co5300", "Touch CST816S 0x15 found", "AXP2101 is online", 16 MB flash, 8 MB octal PSRAM).
// Marked VERIFY: not checked on the board yet.
#pragma once

// ---- display: CO5300 AMOLED over QSPI (4 data lines). No backlight: brightness is a panel command. ----
#define PET_LCD_CO5300   1
#define PET_LCD_W        368
#define PET_LCD_H        448
#define PET_LCD_X_GAP    16      // the glass starts 16 columns into the panel's memory
#define PET_LCD_CS       12
#define PET_LCD_SCK      11
#define PET_LCD_D0       4
#define PET_LCD_D1       5
#define PET_LCD_D2       6
#define PET_LCD_D3       7
#define PET_LCD_TE       (-1)    // the tearing-effect line is not brought to a pin
#define PET_LCD_SPI_MODE 0
#define PET_LCD_SPI_HZ   (40 * 1000 * 1000)
#define PET_LCD_RST_EXIO 1       // I/O expander pins, counted from 1: EXIO1 panel reset,
#define PET_LCD_PWR_EXIO 2       //   EXIO2 panel power (high = on),
#define PET_TP_RST_EXIO  3       //   EXIO3 touch reset,
#define PET_SD_CS_EXIO   8       //   EXIO8 SD card select (kept high: the card is not used)
#define PET_EXIO_OUTPUTS ((1 << (PET_LCD_RST_EXIO - 1)) | (1 << (PET_LCD_PWR_EXIO - 1)) | (1 << (PET_TP_RST_EXIO - 1)) | (1 << (PET_SD_CS_EXIO - 1)))

// ---- shared I2C bus: touch (CST816 0x15), motion (QMI8658 0x6B), clock (PCF85063 0x51), expander (TCA9554 0x20),
//      power chip (AXP2101 0x34), sound chip (ES8311 0x18)
#define PET_I2C_SDA      15
#define PET_I2C_SCL      14
#define PET_I2C_HZ       400000
#define PET_TP_CST816    1
#define PET_TP_ADDR      0x15
#define PET_TP_INT       21      // touch interrupt (active low)
#define PET_IMU_ADDR     0x6B
#define PET_RTC_ADDR     0x51
#define PET_EXIO_ADDR    0x20

// ---- speaker: ES8311 codec (needs its clock and a start-up over I2C) + amplifier with an enable pin ----
#define PET_AUDIO_ES8311 1
#define PET_ES8311_ADDR  0x18
#define PET_ES8311_VOL   0xCC    // DAC volume register (0xBF = 0 dB, half a dB a step). VERIFY by ear.
#define PET_I2S_MCLK     16
#define PET_I2S_BCK      9
#define PET_I2S_WS       45
#define PET_I2S_DOUT     8
#define PET_AMP_EN       46      // high = amplifier on
#define PET_AUDIO_RATE   16000   // 4.096 MHz master clock (256 x), a row of the codec's clock table

// ---- power: AXP2101 (battery gauge, charger, and the PWR key) ----
#define PET_PMU_AXP2101  1
#define PET_PMU_ADDR     0x34
#define PET_BOOT_KEY     0       // BOOT button (usb_main.cpp uses it too: demo drag, hold at power-on = forget Wi-Fi)

// ---- how the board sits in the hand: which motion-sensor axis is screen-right / screen-down (VERIFY on a board) ----
#define PET_IMU_X_SIGN   (1)
#define PET_IMU_Y_SIGN   (-1)
#define PET_IMU_SWAP_XY  0

// ---- local time for the clock and night-time sleep (POSIX TZ). Default: US Central. ----
#ifndef PET_TZ
#define PET_TZ "CST6CDT,M3.2.0,M11.1.0"
#endif
