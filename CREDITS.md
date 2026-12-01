# Credits

- **The Fallout 3 decompilation** (CC0, https://github.com/momusdigital/f3_decomp, https://f3decomp.com): the function
  list this port is built on and its knowledge of the game, including which of its addresses are New Vegas's known
  ones. Its contributors are listed in that project.
- **The Fallout: New Vegas port** (https://github.com/bmbowdish/fnv-mac) and **the FNV decompilation** (CC0,
  https://github.com/momusdigital/fnv_decomp): this port carries over its game fixes (frame rate, Havok, heap, the
  camera for temporal upscaling, the settings window), and the New Vegas function list helped place the C runtime
  functions the decompilation does not cover.
- **Recomp-Framework** (MIT, NightSightProductions): the static recompiler and runtime.
- **Fallout-NV-MacOS** by thetheoryofR (MIT, https://github.com/thetheoryofR/Fallout-NV-MacOS): the D3DX 9 math and
  the DirectShow music graph in Recomp-Framework's win32 runtime are adapted from it (`d3dx9.c`, `dshow.m`, with its
  license notice).
