// The Go functions that C calls back. Go 1.23 to 1.25 declare them in
// _cgo_export.h with __declspec(dllexport) on Windows, after this
// preamble, and clang refuses a declaration that adds dllexport to a
// function already in use (tile57#95). So the first declaration has it
// too. Go 1.27 declares them plain, which keeps it.
#ifndef TILE57_GO_EXPORT_H
#define TILE57_GO_EXPORT_H
#ifdef _WIN32
#define TILE57_GO_EXPORT extern __declspec(dllexport)
#else
#define TILE57_GO_EXPORT extern
#endif
#endif
