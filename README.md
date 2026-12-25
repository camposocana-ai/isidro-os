# Isidro OS

Firmware for small ESP32 boards that act as a mouse for a phone, plus the game logic that decides what to tap.

The board plugs into a phone (USB or Bluetooth), shows up as an ordinary mouse, and plays taps and drags it is told
to play. The same board carries its own touch screen with a clock, settings and a pet hummingbird named Zumbi.

## ⚠️ WARNING: MACROS CAN GET A GAME ACCOUNT BANNED

**Some games forbid automated play. If a game catches taps that a program made, the account can be suspended or
banned for good, with everything on it lost.** Read a game's rules before you use this with it, and never use it on
an account you are not ready to lose. You use this at your own risk.

**AVISO: algunos juegos prohíben el juego automático. Si un juego detecta toques hechos por un programa, la cuenta
puede ser suspendida o eliminada para siempre, con todo lo que tiene. Lee las reglas del juego antes de usar esto y
nunca lo uses en una cuenta que no estés dispuesto a perder. Lo usas bajo tu propio riesgo.**

## What is here

| Folder | What it is |
|---|---|
| `esp32-finger/` | The board firmware, Isidro OS 1.6.0 (PlatformIO, ESP32-S2 and ESP32-S3, including the Waveshare 1.8" touch AMOLED board with Bluetooth). See its own README for boards, flashing and commands; pictures of every screen are in `esp32-finger/preview/`. |
| `iphone-bot/` | Clash Pilot, the iPhone app that reads the screen and sends taps to the board. |
| `Sources/` | The game logic (reading the screen, choosing plays) and the Mac control app. |
| `data/` | Game logic data: card facts, counters, strategy and tuning. |
| `tools/`, `tests/` | Helper scripts and the frozen test set. |

## What is left out on purpose

- Game accounts: no account names, player tags, battle logs, collections or decks. Account names in the code are
  replaced by `account-a`, `account-b`, `account-c`.
- The game's own pictures (card art and screenshots). They belong to the game's maker, so the picture-matching parts
  will not run until you make your own from your own screen.
- Phone ids, home network addresses, Wi-Fi names and passwords, keys and tokens. Scripts read those from files that
  were never part of this project; where an id was written in a script it is now a placeholder
  (`00000000-0000000000000000`, `192.168.1.50`, `YOURTEAMID`).
- The project's history. This is a clean copy.

## Board updates

Signed update files for the boards will be published on this repository's Releases page (none yet). The board checks the signature
before it installs anything and keeps the previous version to fall back to.

## Not affiliated

This is a personal family project. It is not affiliated with, endorsed or sponsored by any game maker. Game names
belong to their owners.

No licence has been chosen yet: you may read the code, and all rights are reserved until one is added.
