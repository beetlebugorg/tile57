<!-- area: Fixes -->
- **The Go binding builds on Windows with Go 1.23, 1.24, and 1.25** (#95). With `CC="zig cc"` it stopped with `redeclaration of ... cannot add 'dllexport' attribute`, and only Go 1.26 and later built it.
