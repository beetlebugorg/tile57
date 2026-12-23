# Serve tiles to a web map

This guide puts a chart in a web page that you can pan and zoom, with [MapLibre GL JS](https://maplibre.org/maplibre-gl-js/docs/) and a small tile server in Go:

![The harbor of Annapolis in a MapLibre map](../img/web-map.webp)

A web map asks the server for tiles, and draws them with a style. tile57 makes all the parts:

| Part | Made by | Address |
|---|---|---|
| The tiles | The server, on demand, with `ComposeSource.Tile` | `/tiles/Z/X/Y` |
| The style: the layers and the colors | `tile57 style` | `/style.json` |
| The symbols | `tile57 sprite-mln` | `/assets/` |
| The fonts | `tile57 emit-glyphs` | `/glyphs/` |

You need the `tile57` program ([Installation](../installation.md)), Go 1.22 or later, a C compiler, and the Go binding ([Build the library](bindings.md#build-the-library)). With no server, a page can also run the full engine in the browser ([WebAssembly](../wasm.md)).

## Bake the chart

In an empty folder:

```sh
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
tile57 bake US5MD1MC.000 -o out
```

For your own charts, give a folder of charts in place of the file.

## Write the style and its files

The folder `web` has the files that the server sends with no change:

```sh
mkdir -p web
tile57 sprite-mln -o web/assets
tile57 emit-glyphs -o web/glyphs
tile57 style --scheme day \
    --source-tiles 'http://localhost:8080/tiles/{z}/{x}/{y}' \
    --sprite http://localhost:8080/assets/sprite-mln \
    --glyphs 'http://localhost:8080/glyphs/{fontstack}/{range}.pbf' \
    -o web/style.json
```

- MapLibre replaces the names in braces, so write them as they are. The quotes keep the shell from changing them.
- The three addresses must be full addresses with `http://`. On another host, write the address that the browser uses.
- `--sprite` is the first part of the names of the files, with no `.png` or `.json`.
- With no `--sprite`, the style has no symbols. With no `--glyphs`, it has no text.
- The source has the zooms 9 to 16. `--minzoom` and `--maxzoom` change them.

## Write the server

`main.go`:

```go
package main

import (
	"fmt"
	"log"
	"net/http"

	tile57 "github.com/beetlebugorg/tile57/bindings/go"
)

func main() {
	c, err := tile57.OpenComposeTree("out")
	if err != nil {
		log.Fatal(err)
	}
	defer c.Close()

	// GET /tiles/Z/X/Y gives one composed MLT tile.
	http.HandleFunc("GET /tiles/{z}/{x}/{y}", func(w http.ResponseWriter, r *http.Request) {
		var z uint8
		var x, y uint32
		address := r.PathValue("z") + " " + r.PathValue("x") + " " + r.PathValue("y")
		if _, err := fmt.Sscan(address, &z, &x, &y); err != nil {
			http.Error(w, "the address is not /tiles/Z/X/Y", http.StatusBadRequest)
			return
		}
		tile, _, err := c.Tile(z, x, y)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		if len(tile) == 0 {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		w.Header().Set("Content-Type", "application/vnd.maplibre-tile")
		w.Write(tile)
	})
	// The page, the style, and the assets.
	http.Handle("/", http.FileServer(http.Dir("web")))
	log.Println("http://localhost:8080/")
	log.Fatal(http.ListenAndServe("localhost:8080", nil))
}
```

The Go binding runs the calls of one compositor one at a time, so the handler needs no lock. For more tiles at the same time, open one compositor for each worker.

## Write the page

`web/index.html`:

```html
<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <link rel="stylesheet" href="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.css">
  <script src="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.js"></script>
  <style>html, body, #map { margin: 0; height: 100%; }</style>
</head>
<body>
<div id="map"></div>
<script>
  fetch("style.json").then((r) => r.json()).then((style) => {
    // The tiles are MLT. MapLibre GL JS 5.12 and later decodes MLT with this option.
    style.sources.chart.encoding = "mlt";
    new maplibregl.Map({ container: "map", style, center: [-76.48, 38.974], zoom: 14 });
  });
</script>
</body>
</html>
```

## Run it

`/path/to/tile57` is the checkout with the Go binding:

```sh
go mod init example.com/chartserver
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=/path/to/tile57/bindings/go
go run .
```

Open `http://localhost:8080/`. To check the server with no browser, ask for a tile on the chart and for one far away:

```console
$ curl -s -o /dev/null -w "%{http_code} %{size_download} bytes\n" localhost:8080/tiles/14/4711/6263
200 109575 bytes
$ curl -s -o /dev/null -w "%{http_code}\n" localhost:8080/tiles/14/0/0
204
```

204 means that no chart is there. MapLibre shows the background of the style.

## When it does not work

Open the console of the browser first: MapLibre writes its errors there.

| Fault | Fix |
|---|---|
| The map is one gray color, and the console says `Unable to parse the tile` | The source has no `encoding`. The tiles are MLT, and the page above sets `encoding` to `mlt`. MapLibre GL JS 5.12 or later reads it. |
| The map is one gray color, and there is no error | The view is not on the chart. The longitude is first in `center`. Compare it with the `bbox` of `tile57 cells`. |
| The areas show, and the symbols or the text do not | The address of `--sprite` or `--glyphs` is wrong. The tab Network of the browser shows the requests with 404. |
| The console names CORS | The page and the tiles have different addresses, such as `localhost` and `127.0.0.1`. Use one. |
| `bind: address already in use` | Another program has the port 8080. Change the port in the server and in the command of the style. |
| `cannot find -ltile57`, or `libtile57.a: No such file` | Build the library in the checkout with `zig build`. |

## Change the settings and the background

The style has the display settings, such as the palette and the safety contour, and the tiles do not. To change a setting, make a new style and keep the tiles ([Build a MapLibre style](../api/style.md)). [Tile schema](../tile-schema.md) gives the layers and the fields of the tiles.

The first layer, `background`, fills the map with the gray for no data. To show another map where no chart is, such as satellite pictures, add its layer directly above `background`. The areas of the chart cover it.

## Before you publish the server

- The tiles have no compression. Add gzip in the server or in the proxy.
- Give the tiles a `Cache-Control` header. They change only when you bake again.
- After a new bake, open a new compositor and close the old one.
