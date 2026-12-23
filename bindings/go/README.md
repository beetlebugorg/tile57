# tile57 for Go

This package gives a Go program the full [tile57](https://beetlebug.org/tile57/) engine: it bakes nautical charts, makes map tiles, and draws pictures. It calls the C library through cgo, and has no other dependency.

> [!WARNING]
> tile57 is not a certified navigation product. Do not use it to navigate.

## Start

The package links the library of its checkout, so build that first. You need Zig 0.17.1, Go 1.22 or later, and a C compiler:

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
zig build
```

In an empty folder, make a module that points to the checkout, and download a sample chart:

```sh
go mod init example.com/chart
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=/path/to/tile57/bindings/go
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

`main.go`:

```go
package main

import (
	"log"
	"os"

	tile57 "github.com/beetlebugorg/tile57/bindings/go"
)

func main() {
	archive, err := tile57.BakeChart("US5MD1MC.000")
	if err != nil {
		log.Fatal(err)
	}
	chart, err := tile57.OpenBytes(archive)
	if err != nil {
		log.Fatal(err)
	}
	defer chart.Close()

	// The harbor of Annapolis: longitude, latitude, zoom, width, height.
	png, err := chart.PNG(-76.48, 38.974, 15, 800, 600, tile57.MarinerDefaults())
	if err != nil {
		log.Fatal(err)
	}
	if err := os.WriteFile("chart.png", png, 0o644); err != nil {
		log.Fatal(err)
	}
}
```

```sh
go run .
```

The program writes `chart.png`.

[Use the bindings](https://beetlebug.org/tile57/guides/bindings/) has a program for a folder of charts, the list of the functions, and the errors of the build. [Serve tiles to a web map](https://beetlebug.org/tile57/guides/web-map/) has a tile server.

## Threads and memory

A `*Source` and a `*ComposeSource` have a lock, so many goroutines can call one handle. Its calls run one at a time. Call `Close` to release the chart. The bytes that a function gives belong to Go.

## Tests

In the checkout:

```sh
cd /path/to/tile57/bindings/go
go test ./...
```

The tests use the sample chart of `testdata/` and need no network.
