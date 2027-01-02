# Installation

Each [release](https://github.com/beetlebugorg/tile57/releases) has programs for macOS, Linux, and Windows, on x86-64 and arm64. Each archive has these files:

- The `tile57` program.
- The static library `libtile57.a`.
- On Windows also the DLL `bin/tile57.dll`, with its import library `lib/dll/tile57.lib`. The DLL shows only the functions of the header.

Which library is for whom: `libtile57.a` puts tile57 into your program, which then needs no other file, and `-ltile57` finds it. For a program that loads the DLL, as MSVC, C#, or Python do, link `lib/dll/tile57.lib` by its whole path and give `tile57.dll` with your program.
- The C header `include/tile57.h`.

The program and the library have the IHO S-101 Portrayal Catalogue in them. They need no other file at run time.

## Homebrew

If you have [Homebrew](https://brew.sh/) on macOS or Linux, install the program from the tap of beetlebug. A new Linux system does not have it: use one of the next two sections there. On Linux, Homebrew also needs a C compiler for this step (`build-essential` on Debian and Ubuntu), and it does not work on Alpine.

```sh
brew install beetlebugorg/tap/tile57
tile57 version
```

## Debian and Ubuntu

Each release has a `.deb` package for `amd64` and for `arm64`. There is no apt repository. To upgrade, download the package of the next release. Set `version` to the version of the release, and run these commands:

```sh
version=0.4.0
arch=$(dpkg --print-architecture)
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57_${version}_$arch.deb
sudo apt install ./tile57_${version}_$arch.deb
```

A minimal system has no `curl`: run `apt update` and `apt install curl` as root first. If you are root, leave out `sudo` here and in the next section.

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

The Linux program needs no C library of the system, so it also runs on a system with musl, such as Alpine. Set `version` and `target`, and run these commands:

```sh
version=0.4.0
target=x86_64-linux-gnu
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57-$version-$target.tar.gz
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/SHA256SUMS
grep "$target" SHA256SUMS | sha256sum -c
tar xzf tile57-$version-$target.tar.gz
sudo install -m755 tile57-$version-$target/bin/tile57 /usr/local/bin/
tile57 version
```

On macOS, write `shasum -a 256 -c` in place of `sha256sum -c`.

1.0.0-beta1 has checksums and no signature, as we build its files on our own computers. From the first release that GitHub builds, a release also has `SHA256SUMS.sig`, the Ed25519 signature of `SHA256SUMS` by the owner of tile57. The public key is in [`tools/release/key.txt`](https://github.com/beetlebugorg/tile57/blob/main/tools/release/key.txt). To check the signature, download all files of the release into one folder, and run this command in a checkout of tile57:

```sh
zig run tools/release/verify.zig -- FOLDER
```

The macOS programs are not notarized. If Gatekeeper does not open the program, remove the quarantine attribute from the folder before you install it. Homebrew does this step for you.

```sh
xattr -dr com.apple.quarantine tile57-$version-$target
```

## Build from source

The build needs git and Zig 0.17.1, and no other tool: no CMake and no system libraries. With another version of Zig it stops with an error that names both versions. Download Zig 0.17.1 from [ziglang.org/download](https://ziglang.org/download/), and put it in a folder of the `PATH`. PyPI has the same compiler, for a computer that has Python and does not reach that site. This makes a program `zig` from it:

```sh
python3 -m venv zig-venv
zig-venv/bin/pip install ziglang==0.17.1
printf '#!/bin/sh\nexec "%s" -m ziglang "$@"\n' "$PWD/zig-venv/bin/python" > zig-venv/bin/zig
chmod +x zig-venv/bin/zig
export PATH="$PWD/zig-venv/bin:$PATH"
```

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
git submodule update --init --recursive
zig build
zig build test
```

The submodule command gets the IHO S-101 Portrayal Catalogue in `vendor/`. `zig build` does not install the program: run it as `zig-out/bin/tile57`, or copy it to a folder of the `PATH`. You can leave out `zig build test`: it runs the unit tests, and takes longer than the build. The build writes these files:

| File | Description |
|--------|-----------|
| `zig-out/bin/tile57` | The `tile57` program: bake, render, and inspect charts, and write the portrayal assets ([The CLI](cli.md)). |
| `zig-out/lib/libtile57.a` | The static library of the [C API](c-api.md) (`include/tile57.h`). |

The catalogue is necessary at build time only. `zig build` embeds the catalogue in the program with `@embedFile`: the symbols, the line styles, the area fills, and the color profile. The portrayal rules are in Zig. A build for development also has the Lua rules of the catalogue, with Lua 5.4 from `vendor/lua`, so the host needs no Lua. In a release build, `-Dlua-rules` keeps them.

## Use the Zig package

The engine is a Zig package with the name `tile57`. Add it to a project from the tag of a release:

```sh
zig fetch --save "https://github.com/beetlebugorg/tile57/archive/refs/tags/v0.4.0.tar.gz"
```

Then add the module to the build of your program:

```zig
const tile57 = b.dependency("tile57", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tile57", tile57.module("tile57"));
```

The fetcher of Zig does not get git submodules. The package gets the portrayal catalogue as a lazy dependency, so it needs no submodule step. [Zig API](zig-api.md) gives the API of the module.

## Environment variables

| Name | Description |
|---|---|
| `TILE57_S101_RULES` | A folder of S-101 portrayal rules for raw S-57 charts. The rules are in the program, so set this variable only to use another catalogue. It needs a build with the Lua rules (`-Dlua-rules`). It applies when a caller gives `NULL` (C) or `null` (Zig) for the rules folder. |
| `TILE57_FONT_FALLBACK` | A TrueType file or collection for the scripts that the embedded font does not have. `tile57 png`, `tile57 pdf`, and `tile57 ascii` read it ([Known limitations](limitations.md)). |

On the command line, `--rules DIR` sets the rules folder of one command, and a CATALOG argument sets the catalogue of the asset commands. An explicit path has priority over the embedded catalogue. Own rules are Lua files, and they need a build with the Lua rules (`-Dlua-rules`). They run without the io, os, and debug libraries of Lua.

Next: [Getting started](getting-started.md) bakes a chart and gets a tile.
