// iosayudante: picks the board's pin file. A build flag names the board; none = the first one (1.46" round).
// The pet's screen size (PET_W / PET_H in pet/zumbi.h) comes from the same build flags and must match PET_LCD_W / _H.
#pragma once
#if defined(PET_BOARD_AMOLED18)
#include "amoled18.h"
#define PET_BOARD_NAME "amoled18"
#else
#include "round146.h"
#define PET_BOARD_NAME "round146"
#endif

// what the older pin file does not say (same values as before for the round board)
#ifndef PET_LCD_SPI_MODE
#define PET_LCD_SPI_MODE 3
#endif
#ifndef PET_LCD_X_GAP
#define PET_LCD_X_GAP 0
#endif
#ifndef PET_EXIO_OUTPUTS
#define PET_EXIO_OUTPUTS ((1 << (PET_LCD_RST_EXIO - 1)) | (1 << (PET_TP_RST_EXIO - 1)))
#endif
