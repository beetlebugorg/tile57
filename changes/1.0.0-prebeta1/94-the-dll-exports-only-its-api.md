<!-- area: Fixes -->
- **A shared library of tile57 exports only the functions of `tile57.h`** (#94). The DLL of Windows also exported 38 names of the embedded Lua (`tg_embedded_lua*`, `tgc_*`, `tgp_*`). They stay inside the library now.
