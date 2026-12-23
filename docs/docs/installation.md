# Installation

Each [release](https://github.com/beetlebugorg/tile57/releases) has the `tile57` program, the C library, and the C header, for macOS, Linux, and Windows on x86-64 and arm64. One package has everything: the program and the library have the S-101 Portrayal Catalogue of the IHO and the fonts in them, and need no other file at run time.

| You want | Do this |
|---|---|
| The program on macOS or Linux | [Homebrew](#homebrew) |
| The program and the C library on Debian or Ubuntu | [The `.deb` package](#debian-and-ubuntu) |
| The program and the C library on any platform | [The archive of the release](#download-an-archive) |
| tile57 in a Zig program | [Use the Zig API](zig-api.md) |
| tile57 in a Go or JavaScript program | [Use the bindings](guides/bindings.md) |
| The newest code | [Build from source](#build-from-source) |

## Homebrew

```sh
brew install beetlebugorg/tap/tile57
```

## Debian and Ubuntu

Set `version` to the version of the release. For arm64, write `arm64` in place of `amd64`:

```sh
version=0.4.0
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57_${version}_amd64.deb
sudo apt install ./tile57_${version}_amd64.deb
```

There is no apt repository. To upgrade, install the package of the next release in the same way.

## Download an archive

Set `version` to the version of the release and `target` to your platform:

| Platform | `target` |
|---|---|
| macOS on Apple silicon | `aarch64-macos` |
| macOS on Intel | `x86_64-macos` |
| Linux on arm64 | `aarch64-linux-gnu` |
| Linux on x86-64 | `x86_64-linux-gnu` |

```sh
version=0.4.0
target=aarch64-macos
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57-$version-$target.tar.gz
curl -fsSLO https://github.com/beetlebugorg/tile57/releases/download/v$version/SHA256SUMS
shasum -a 256 -c SHA256SUMS --ignore-missing
tar xzf tile57-$version-$target.tar.gz
sudo install -m755 tile57-$version-$target/bin/tile57 /usr/local/bin/
```

The third command compares the archive with the published hash, and prints `OK`. The folder of the archive has these files:

| File | Description |
|---|---|
| `bin/tile57` | The program. |
| `lib/libtile57.a` | The static library of the [C API](c-api.md). |
| `include/tile57.h` | The header of the C API. |

On Windows, download the `.zip` file of `x86_64-windows-gnu` or `aarch64-windows-gnu` from the [release page](https://github.com/beetlebugorg/tile57/releases). Extract it, and add its folder `bin` to the `PATH`.

## Check the installation

Print the version. Then download the sample chart, the harbor of Annapolis from NOAA, and draw it:

```console
$ tile57 version
tile57 0.4.0
$ curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
$ tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 800x600 -o chart.png
wrote chart.png: view -76.4800,38.9740 z15.00, 800x600px, ... draw ops, 301873 bytes
```

![The harbor of Annapolis, drawn from the sample chart](img/gen/annapolis-day.png)

[Getting started](getting-started.md) continues with this chart.

## Build from source

The build needs Git and Zig 0.17.1, and no other tool: no CMake, no Lua, and no system library. Download Zig from [ziglang.org/download](https://ziglang.org/download/), and put its folder in the `PATH`.

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
zig build
```

The first build downloads the portrayal catalogue and compiles the full engine, which can take some minutes. It writes `zig-out/bin/tile57` and `zig-out/lib/libtile57.a`. The header is `include/tile57.h`. A build from source reports the version `0.0.0-dev`.

[Contributing](contributing.md) gives the tests and the other build steps.

## When it does not work

| Fault | Fix |
|---|---|
| macOS says that it cannot open `tile57` or cannot verify it. | The programs of the archive are not notarized. Remove the quarantine attribute before you install the program: see the command below the table. Homebrew does this step for you. |
| `tile57: command not found` | The folder of the program is not in the `PATH`. Open a new terminal, or give the full path, such as `/usr/local/bin/tile57`. |
| `curl: (22) The requested URL returned error: 404` | The release has no file with this version and target. Compare the name with the [release page](https://github.com/beetlebugorg/tile57/releases). |
| `cannot execute binary file` or `Bad CPU type in executable` | The archive is for another platform. `uname -sm` prints yours. |
| The Zig build stops with `unable to connect` or an error of a download. | The first build needs the network for the portrayal catalogue. In a checkout, `git submodule update --init vendor/S-101_Portrayal-Catalogue` gets it with Git, and the build then needs no network. |

```sh
xattr -dr com.apple.quarantine tile57-$version-$target
```

[Troubleshoot](guides/troubleshoot.md) has the error texts of the program.

## Environment variables

The program and the library need none of these variables:

| Name | Description |
|---|---|
| `TILE57_S101_RULES` | A folder of S-101 portrayal rules to use in place of the rules in the program. It applies when a caller gives no folder: `NULL` in C, `null` in Zig, and no `--rules` on the command line. |
| `TILE57_FONT_FALLBACK` | A TrueType file or collection for the scripts that the embedded font does not have, such as Chinese. `tile57 png`, `tile57 pdf`, and `tile57 ascii` read it ([Known limitations](limitations.md)). |
