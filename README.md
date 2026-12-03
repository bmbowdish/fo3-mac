# Fallout 3 for Apple Silicon Macs

A native Apple Silicon port of Fallout 3 (PC version 1.7.0.3, GOG). `Fallout3.exe` and the DLLs it ships with are
translated ahead of time to C by [Recomp-Framework](https://github.com/bmbowdish/Recomp-Framework)'s 32-bit Windows
target, compiled for arm64 and linked with a native runtime: Direct3D 9 on Metal (with MetalFX upscaling), DirectSound
and DirectShow on CoreAudio, DirectInput on Cocoa. No emulator, Rosetta or Wine runs with the game.

- **Work in progress.** The game starts and plays; not everything has been tested.
- **No script extender.** This is the plain game: FOSE plugins and mods that need FOSE do not work.
- **You need the game.** Nothing of the game is in this repository: no game files, no assets, no executables. The
  build reads your own `Fallout3.exe`, and the game reads your own `Data` folder.
- **Not a way around buying the game.** It must not be used to play or share the game without a copy of your own.

## Parts

This repository holds the port itself. The rest are git submodules, each with its own license:

| Folder | Repository | License | What it is |
|---|---|---|---|
| (this one) | fo3-mac | GPL-3.0-or-later | The game's settings for the runtime, the settings window, game fixes, the build |
| `framework/` | [Recomp-Framework](https://github.com/bmbowdish/Recomp-Framework), branch `main` | MIT | The static recompiler and the runtime |
| `decomp/` | [f3_decomp](https://github.com/momusdigital/f3_decomp) | CC0 1.0 | The decompilation: the source of the function list (optional) |

## What you need

- An Apple Silicon Mac, macOS 14 or later, with the Xcode command line tools.
- Python 3 with the packages `capstone` (for the translator) and `lief` (for `make app`, which takes the app's icon
  from the game's files), installed in a virtual environment as the steps below show.
- Your own copy of the game for PC, version 1.7.0.3, from GOG. (The decompilation also matches Steam's executable
  downgraded to 1.7.0.3 with the Fallout Anniversary Patcher; that copy is untested here and needs Games for Windows
  Live's `xlive.dll` replaced the way GOG's is.)

## Install

There is no download of the finished app: it contains code translated from the game's executable, so each person
builds it from their own copy of the game.

1. Get the game's folder onto the Mac: the folder with `Fallout3.exe` and `Data` in it, from an installed GOG copy.
   The port only reads it; saves and settings are kept elsewhere.
2. Install the Xcode command line tools (`xcode-select --install`).
3. Get the code, and give the build its own Python with the two packages it needs:

   ```
   git clone https://github.com/bmbowdish/fo3-mac && cd fo3-mac
   git submodule update --init framework
   git -C framework submodule update --init --recursive third_party/dxvk third_party/dxbc-spirv third_party/spirv-cross
   python3 -m venv .venv
   .venv/bin/pip install capstone lief
   ```

   Then say where the game and that Python are, once, in a file named `local.mk` in this folder:

   ```
   GAME_DIR = /path/to/Fallout 3
   PYTHON   = .venv/bin/python3
   APP_ICON = /path/to/Fallout 3/F3icon.ico
   ```

   and build:

   ```
   make gen
   make boot
   make app
   ```

   `make gen` translates the executable and its DLLs to C, `make boot` builds `build/Fallout3`, and `make app` builds
   `build/Fallout 3.app`. The first build takes a while: the whole game is translated and compiled.
4. Move `build/Fallout 3.app` wherever you like and open it. The first time, it asks for the game folder and remembers
   it. Because the app is built on your Mac and not notarized, macOS may ask you to confirm opening it (right-click
   the app, Open).

## Build notes

`GAME_DIR` and `PYTHON` can also be given on the `make` command line. The game folder is looked for, in order: where
`FO3_GAME_DIR` points, the folder chosen before, the folders above the program, the build's `GAME_DIR`, and then a
folder panel asks. Run `make gen` again after changing `hooks.txt`, `patches.txt`, `native.txt` or the function
lists. Settings and saves go to `userdata` in this folder (`My Games/Fallout3` inside it, as on Windows) or to
`~/Library/Application Support/fo3-recomp`: the settings window's "Settings and saves" picks which. `FO3_DATA_DIR`
picks another folder, and a build run from outside this folder always uses Application Support.

The `decomp/` submodule is only needed to remake `funcs.txt` (`make funcs`).

GOG's copy of the game ships `xlive.dll`, a small stand-in for Games for Windows Live that answers the game's calls
offline; it is translated along with the game like the other DLLs.

## Running

A settings window (the counterpart of the Windows launcher's Options) opens at start and writes the same INI files the
Windows launcher does. Hold Option while opening the app to show it when it is turned off.

| Setting | |
|---|---|
| `FO3_LAUNCHER=0` / `1` | Skip the settings window / always show it |
| `FO3_GAME_DIR=dir` | The game folder |
| `FO3_WIDTH`, `FO3_HEIGHT`, `FO3_FULLSCREEN=1` | Display mode when the settings window is skipped |
| `FO3_FPS_FIX=0` | Turn off the game clock and Havok fixes for frame rates above 60 (on by default) |
| `FO3_FAST_LOAD=0` | Turn off reading archives and plugins ahead in parallel (on by default) |

The renderer's own settings (`RT_...`: MetalFX upscaling, render scale, VSync, the Metal HUD) are in
Recomp-Framework's README.

## What the port changes in the game

| | |
|---|---|
| C runtime math | The game's statically linked `sin`, `pow`, `log10`… run as native code (`native.txt`): their x87 code passes flags across calls, which translated code does not keep |
| Game clock | `BSTimer::Update` measures frames with a precise clock instead of whole milliseconds with a 10 ms floor, so game time keeps pace with real time above 100 fps |
| Havok | The physics step follows the frame time above 60 fps (as New Vegas Tick Fix does on Windows) |
| Memory | The game's `MemoryManager` runs on the runtime's heap (mimalloc), as heap replacers do on Windows |
| Upscaling | The scene camera is read each frame for MetalFX temporal upscaling's motion vectors |
| Loading | Archives and plugins are read ahead in parallel; the task thread's 50 ms wait is 1 ms |

## Layout

| Path | What it holds |
|---|---|
| `Makefile`, `game.c`, `launcher.m`, `fastload.c` | The build, the game's settings for the runtime, the settings window, parallel loading |
| `funcs.txt`, `extra_funcs.txt`, `export_funcs.py` | Exact function starts for the translator, from the decompilation's `build/units.json`, plus the C runtime's |
| `hooks.txt`, `patches.txt`, `native.txt` | Code run at given addresses, instructions replaced by C, functions replaced by native ones |
| `tools/` | `run.sh` (a test run), and the scripts used to find addresses: `match_fnv.py`, `map_global.py`, `xref.py`, `xdis.py` |

## Credits

See `CREDITS.md`.

## License

The code in this repository is GPL-3.0-or-later, Copyright (C) 2026 Braden Bowdish; the text is in `LICENSE`.
`funcs.txt` is made from the decompilation's function list, which is CC0 1.0. Each submodule keeps its own license,
as in the table above.

None of these licenses grants any right in Fallout 3, its code, data, assets or trademarks, or in the libraries linked
into it. Those belong to their owners. No game file, and no code generated from the game's executable, is part of this
repository. Nothing here works without the game: you need your own legally obtained copy.

Fallout, Fallout 3, Bethesda, Bethesda Softworks, Bethesda Game Studios and ZeniMax are trademarks or registered
trademarks of ZeniMax Media Inc., a Microsoft company, in the U.S. and/or other countries. GOG is a trademark of GOG
sp. z o.o. The libraries linked into the game belong to their owners: Gamebryo (Gamebase Co., Ltd.), Havok
(Microsoft), SpeedTree (Interactive Data Visualization, Inc., part of Unity) and FaceGen (Singular Inversions Inc.).
All other trademarks belong to their respective holders. This project is not affiliated with or endorsed by any of
them.
