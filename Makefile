# Fallout 3 (PC 1.7.0.3, GOG) on Recomp-Framework's win32 target.
#   make gen      translate Fallout3.exe and its DLLs to C (needs Python 3 + capstone)
#   make boot     build build/Fallout3 (macOS, Xcode command line tools)
#   make app      build build/Fallout 3.app
# GAME_DIR is the game folder (Fallout3.exe, Data\, the DLLs). The exe is read at build time only.
# Set it on the command line or in local.mk (not tracked):   GAME_DIR = /path/to/Fallout 3
FW        = framework
DECOMP    = decomp
-include local.mk
GAME_DIR ?= game
# orig.exe: a link to $(GAME_DIR)/Fallout3.exe (the framework's rules don't quote paths with spaces)
GAME_EXE  = orig.exe
APP_NAME  = Fallout3
APP_FILE  = Fallout 3
BUNDLE_ID = com.bmbowdish.fo3-recomp
GAME_SRC  = game.c launcher.m fastload.c
NATIVE    = native.txt
PATCHES   = patches.txt
# exact function starts for the translator: the decompilation's function list (decomp/build/units.json) plus
# extra_funcs.txt. funcs.txt is kept in the repository, so the decomp checkout is only needed to remake it.
FUNCS     = funcs.txt
HOOKS     = hooks.txt
# DLLs the game ships, recompiled with it (dependencies first). xlive.dll is GOG's replacement for Games for
# Windows Live: a small DLL answering the game's GFWL calls offline.
MODULE_DIR = $(GAME_DIR)
MODULES    = libvorbis.dll@0x20000000 libvorbisfile.dll@0x20200000 binkw32.dll@0x20400000 xlive.dll@0x20600000
D3D9_BACKEND = metal
# no WMV video in FO3 (its videos are Bink): no Windows Media reader, no FFmpeg
WMV = 0
# the framework's opt-in build and translator behaviours (framework/win32/win32.mk, sm3msl.mk): the same as the
# New Vegas port's, which this port was made and tested with
DISCOVER2 = 1
CXX_EH = 1
SHADER_INVARIANCE = 1
SM3_PP_FULL = 1
DEV_INFO_PLIST = 1
METAL_HUD = 1

funcs: $(DECOMP)/build/units.json extra_funcs.txt export_funcs.py
	python3 export_funcs.py $(DECOMP)/build/units.json funcs.txt extra_funcs.txt

include $(FW)/win32/win32.mk

# dev builds find the game folder the Makefile points at (relative to this folder: the binary resolves it from build/..)
CFLAGS += -DFO3_DEV_GAME_DIR='"$(GAME_DIR)"'
orig.exe:
	ln -sf "$(GAME_DIR)/Fallout3.exe" $@
gen: orig.exe
boot: orig.exe

FRAMEWORKS += -lz
