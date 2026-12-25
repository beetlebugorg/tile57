# Installation

Each [release](https://github.com/beetlebugorg/tile57/releases) has programs for macOS, Linux, and Windows, on x86-64 and arm64. Each archive has these files:

- The `tile57` program.
- The static library `libtile57.a`.
- The C header `include/tile57.h`.

The program and the library have the IHO S-101 Portrayal Catalogue in them. They need no other file at run time.

## Homebrew

On macOS and Linux, install the program from our Homebrew tap:

```sh
brew install beetlebugorg/tap/tile57
tile57 version
```

## Debian and Ubuntu

Each release has a `.deb` package for `amd64` and for `arm64`. There is no apt repository. To upgrade, download the package of the next release. Set `version` to the version of the release, and run these commands:

```sh
version=0.4.0
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57_${version}_amd64.deb
sudo apt install ./tile57_${version}_amd64.deb
```

## Download the program

Each release has an archive for each platform, `tile57-VERSION-TARGET.tar.gz`, and a `.zip` for Windows. TARGET is the Zig target triple:

| Platform | TARGET |
|---|---|
| macOS on Apple silicon | `aarch64-macos` |
| macOS on Intel | `x86_64-macos` |
| Linux on arm64 | `aarch64-linux-gnu` |
| Linux on x86-64 | `x86_64-linux-gnu` |
| Windows on arm64 | `aarch64-windows-gnu` |
| Windows on x86-64 | `x86_64-windows-gnu` |

Set `version` and `target`, and run these commands:

```sh
version=0.4.0
target=aarch64-macos
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57-$version-$target.tar.gz
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/SHA256SUMS
shasum -a 256 -c SHA256SUMS --ignore-missing
tar xzf tile57-$version-$target.tar.gz
sudo install -m755 tile57-$version-$target/bin/tile57 /usr/local/bin/
tile57 version
```

The macOS programs are not notarized. If Gatekeeper does not open the program, remove the quarantine attribute from the folder before you install it. Homebrew does this step for you.

```sh
xattr -dr com.apple.quarantine tile57-$version-$target
```

## Build from source

The build needs Zig 0.17.1 and no other tool: no CMake and no system libraries. Download Zig 0.17.1 from [ziglang.org/download](https://ziglang.org/download/), and put it in a folder of the `PATH`.

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
git submodule update --init --recursive
zig build
zig build test
```

The submodule command gets the IHO S-101 Portrayal Catalogue in `vendor/`. `zig build` writes these files:

| File | Description |
|--------|-----------|
| `zig-out/bin/tile57` | The `tile57` program: bake, render, and inspect charts, and write the portrayal assets ([The CLI](cli.md)). |
| `zig-out/lib/libtile57.a` | The static library of the [C API](c-api.md) (`include/tile57.h`). |

The catalogue is necessary at build time only. `zig build` embeds the catalogue in the program with `@embedFile`: the Lua portrayal rules, the symbols, the line styles, the area fills, and the color profile. The build also compiles Lua 5.4 from `vendor/lua`, so the host needs no Lua.

## Use the Zig package

The engine is a Zig package with the name `tile57`. In the folder of your project, with Zig 0.17, add it from `main`:

```sh
zig fetch --save "git+https://github.com/beetlebugorg/tile57#main"
```

`zig fetch` writes the commit into your `build.zig.zon`, so your build stays the same until you fetch again. The package of release 0.4.0 does not work this way: it needs Zig 0.16 and does not bring its catalogue.

Then add the module to your `build.zig`, after the line that makes `exe`:

```zig
const tile57 = b.dependency("tile57", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tile57", tile57.module("tile57"));
```

The first build compiles the engine, so it takes longer than the next ones. The package gets the portrayal catalogue by itself, so there is no submodule step. [Get a tile from Zig](getting-started.md#get-a-tile-from-zig) has a program to try, and [Zig API](zig-api.md) gives the API of the module.

## Environment variables

| Name | Description |
|---|---|
| `TILE57_S101_RULES` | A folder of S-101 portrayal rules for raw S-57 charts. The rules are in the program, so set this variable only to use another catalogue. It applies when a caller gives `NULL` (C) or `null` (Zig) for the rules folder. |
| `TILE57_FONT_FALLBACK` | A TrueType file or collection for the scripts that the embedded font does not have. `tile57 png`, `tile57 pdf`, and `tile57 ascii` read it ([Known limitations](limitations.md)). |

On the command line, `--rules DIR` sets the rules folder of one command, and a CATALOG argument sets the catalogue of the asset commands. An explicit path has priority over the embedded catalogue. The rules run without the io, os, and debug libraries of Lua.

Next: [Getting started](getting-started.md) bakes a chart and gets a tile.
