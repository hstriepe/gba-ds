# GBA DS on macOS

The `macos` branch of this fork (hstriepe/gba-ds) ports GBA DS to macOS 14+ on Apple silicon. It is a normal windowed Mac app with a menu bar, and the dual-screen player of [GB App Builder](https://github.com/hstriepe/mac-mgba), which builds a Mac app for a single GBA game with it.

## Building

```sh
scripts/build-macos.sh        # → build/macos/GBA DS.app (ad-hoc signed)
IDENTITY="Developer ID Application: …" scripts/build-macos.sh
make && make tools            # afterwards: build/macos/gba-ds, build/macos/harness (libpng from Homebrew)
```

The first run builds mGBA (the commit in `scripts/mgba-options.sh`, with the same options as the other builds) and a static SDL2 into `deps/`, so the app needs nothing installed. libmgba is built again when that commit or the options change (a stamp in `deps/mgba/build-macos`; `M_CORE_GB` came with the Game Boy games). It needs Xcode's command line tools, cmake and git.

## What the port changes

| Where | What |
|---|---|
| `Makefile` | A Darwin case (no `CROSS`): clang, arm64, `-mmacosx-version-min=14.0`, `deps/mgba/build-macos`, `deps/sdl-macos` (static), `src/macos.m`, the system's zlib and iconv. `make tools` finds Homebrew's libpng. |
| `src/macos.h`, `src/macos.m` | Folders: the bundle's `Resources` stands in for the app folder (`gba-ds.cfg`, `gamecontrollerdb.txt`); the data folder is in Application Support (below). The menu bar, whose commands go to `game.c` (`mac_command`). `macos_renderer_opaque`. |
| `src/macos.m` (window) | The media window, as GB App Builder's GB Player: the title bar over the picture (`NSWindowStyleMaskFullSizeContentView`), shown with the mouse in its top 28 points and hidden 2 s after; Borderless Window (`mac_borderless`, floating); Lock Aspect Ratio (`mac_lock_aspect`, the layout's shape); the pointer hidden in full screen; the display kept awake while a game runs (`mac_keep_awake`); Game › Pause and `mac_pause_inactive` (`macos_hold`: game.c runs no frames). The checks run from the game loop every 0.1 s (`macos_game_paused`): SDL's event pump gives an `NSTimer` no turn, and SDL is the window's delegate, so full screen is seen from the style mask. After full screen SDL puts its own style and size back; the window's frame from before is put back for a second (in the new layout's shape if that changed). |
| `src/config.c`, `config.h` | Mac-only keys in `prefs.cfg`: `mac_borderless`, `mac_lock_aspect` (on), `mac_keep_awake` (on), `mac_pause_inactive`; `overlays` off by default. |
| `src/macos.m` (sound), `src/emu.c` | GB Player's "Clean up GBA music" (`mac_audio_filter`, on): after `SDL_AudioStream` resamples to the device's rate, an 8th-order Butterworth low-pass at 0.45 × the game's DirectSound mix rate (`emu_gba_mix_rate`: FIFO A's timer, 4–48 kHz) and a 10 Hz DC blocker; not for GB games or unbounded fast-forward. Each retune is logged (`music filter: mix rate … Hz`). |
| `src/macos.m` (Settings, Cheats, menus) | Settings… (⌘,): a native window with GB Player's tabs over GBA DS's own settings: rows of the settings table (`config_setting`: a checkbox for On/Off, a pop-up from its choices, a slider for a number) go through `MacGameHooks.setting` → game.c `mac_setting` (written to `prefs.cfg` for all games, then `setting_applied`, as the pause menu's "All games"; between games straight into the config); Mac rows are the `mac_*` keys; Use the GBA BIOS writes `gba_bios` to `library.cfg`. Controls: the keyboard's keys (`mac_key_<name>` = SDL scancode; a key pressed in the window goes through SDL's `darwin_scancode_table`, from `deps/SDL2`), read in ui.c. Cheats… lists `cheats.items` with checkboxes (`mac_cheat_toggle`). Game menu: state slots 0–9, state to and from a file, battery save import (copied over `gp.sav`, the old one as `.bak`, the game started again without its resume state) and export, Fast Forward, Mute, Take Screenshot. |
| `src/macos.m` (BIOS) | A game's app with `Resources/BIOS/gba_bios.bin` (GB App Builder adds it) copies it to the data folder's `bios/`; on a first run (no `states/` yet) `gba_bios = 1` goes to `library.cfg`, as states saved without a BIOS don't load with one. With it and `mac_bios_intro` (on), a new start or Restart shows the boot animation (`emu_set_skip_bios(false)`, then a reset). |
| `src/main.c` | `__APPLE__`: `macos_resource_dir` instead of `/proc/self/exe`; `macos_setup` instead of `data_dir_setup` (the bundle is read-only); no EmulationStation, BananaOS or updates; the menu bar after `ui_init`. Logs a quit on a signal. |
| `src/ui.c`, `ui.h` | The window at 3× in the shape of its layout. `ui_set_layout` and `ui_window_scale` (the window keeps its scale when the layout changes). The mouse cursor stays visible. Keys held with Command are the menu bar's, not the game's. The Metal layer is made opaque (see below). The test SHOT is opaque too. Logs a quit asked for by the system. |
| `src/game.c` | `mac_command`: the pause menu, quick save and load (then `second_new_subject`), restart (`restart_game`), View › Stacked and Side by Side, each a toggle between its layout and one screen (kept in `prefs.cfg` as `layout`), swap screens, the LCD shader, window sizes. The log file's path via `F_GETPATH`. |
| `src/library.c` | No first-run language question on macOS (`library_language_ask_built`, as on the web): one game's app, in the system's language. |
| `src/mapcap.c`, `logo.c`, `library.c`, `ui.c` (the ROM checksum thread) | Background threads use a QoS class on macOS. `syscall(SYS_gettid)` is a different system call there. |
| `scripts/build-macos.sh`, `macos/GBA DS Help.html` | The app bundle (icon from `assets/brand/gba-ds-icon.png`) and its help page. |

Merged with v1.6.5 (2026-11-28): Metroid Fusion starts in a GB App Builder app, stacked, the logo on the second screen; View › Stacked and Game › Restart work; the app notarizes.

Linux, Android and the web build are unchanged: everything new is in `#ifdef __APPLE__` or Darwin-only Makefile lines.

### mGBA's alpha byte

The software renderer leaves flag bits in each pixel's top byte. On Linux the display ignores it. On macOS, SDL's Metal layer composited with it, and much of the game screen came out black: in Metroid: Zero Mission, the HUD, Samus and most of the room. `macos_renderer_opaque` sets the layer's `opaque` (for OpenGL, the window's), so alpha inside the renderer still works (HUD canvases, logos) but the window shows every pixel.

## Running

- **GBA DS.app** opens the game list. ROMs go in `~/Library/Application Support/GBA DS/roms` unless `rom_dir` says otherwise, and that folder is also the data folder. To run a game directly: `GBA\ DS.app/Contents/MacOS/gba-ds GAME.gba` (any option from `--help`).
- **A game's app** (GB App Builder) has `Resources/Game/game.json` (`romFile`, `dataFolder`) and the ROM beside it, and starts straight into the game. Its data folder is `~/Library/Application Support/mGBA Games/<dataFolder>/GBA DS`, or `Yoshi/<dataFolder>/GBA DS` when `game.json` has `"dataRoot": "Yoshi"` (apps built by Yoshi, GB App Builder's multi-system successor; any `dataRoot` names the folder in Application Support). The battery save goes in `<dataFolder>/saves`, or `savegamePath` from that folder's `config.ini`, else from `Resources/Game/defaults.ini`. That is the same file the builder's own (GB Player or Yoshi Player) apps use. `Resources/gba-ds.cfg` holds the builder's starting `layout`.
- **Layouts:** a window shows `single`, `span-v` (stacked) or `span-h` (side by side). `auto` and `dual` (from `gba-ds.cfg`, `prefs.cfg` or the command line) become `span-v` (`macos_settle_layout`, after every settings file). View › Stacked (⌘D) switches between `span-v` and `single`, View › Side by Side (⇧⌘D) between `span-h` and `single`.
- **No bezel:** on the Mac `overlays` defaults to `off`, so full screen and a window larger than the picture show it on black. Display › Overlays in the pause menu can still turn GBA DS's bezel (or the player's own PNGs) on, kept in `prefs.cfg`.

## Testing

The offscreen video driver needs EGL, which macOS doesn't have. Tests run in a real window (the cocoa driver), and the input-script SHOT works as usual:

```sh
SDL_AUDIODRIVER=dummy build/macos/gba-ds --data_dir=/tmp/t --save_dir=/tmp/t \
  --quick_bar_hint=0 --input-script=script.txt GAME.zip
```

Checked so far (2026-11-21): Metroid Fusion and Metroid: Zero Mission play at full speed (Metal). Zero Mission's map is captured onto the second screen. The menu bar's layout commands work and are kept, and a GB App Builder app finds its game, data folder and shared save. The harness (`make tools`) renders a Zero Mission state the same as plain libmgba.
