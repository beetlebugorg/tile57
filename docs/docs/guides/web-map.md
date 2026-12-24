# Serve tiles to a web map

This guide serves the composed tiles of a baked library over HTTP, with a MapLibre style, its sprite, and its glyphs. A MapLibre GL JS page then shows the chart. The server uses the [Go binding](bindings.md). A server in C makes the same calls (`tile57_compose_tree` and `tile57_compose_tile`).

The [live demo](https://beetlebug.org/tile57/demo/) uses another way: the full engine runs in the browser as WebAssembly, and draws with WebGPU ([WebAssembly](../wasm.md)).

## Bake the charts

```sh
tile57 bake ENC_ROOT -o out
```

For a test, use the sample chart: `tile57 bake US5MD1MC.000 -o out`.

## Write the style and its assets

Make a folder `web` for the files that the server sends with no change:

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

`tile57 sprite-mln` writes two sheets: the symbols (`sprite-mln`) and the area fill patterns (`sprite-mln-pat`). The style names both in its sprite array.

The style has a vector source `chart` with the tile URL, the zooms 9 to 16 (`--minzoom` and `--maxzoom` change them). The sprite adds the symbol and pattern layers, and the glyphs add the text layers.

The first layer, `background`, fills the map with the gray for no data (the color token `NODTA`). You see it where no chart gives a depth or land. The background is opaque. With a sprite, a second background layer, `background-pattern`, lays the dashes of the pattern NODATA03 on the gray, as S-52 asks. To show another source where no chart is, such as satellite pictures, add its layer directly above `background-pattern`. The area fills of the chart cover it.

## Write the tile server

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
		if _, err := fmt.Sscan(r.PathValue("z"), &z); err != nil {
			http.Error(w, "bad z", http.StatusBadRequest)
			return
		}
		fmt.Sscan(r.PathValue("x"), &x)
		fmt.Sscan(r.PathValue("y"), &y)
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

The compositor is not safe for calls from more than one thread at a time ([Use the C API](../c-api.md#lifetime-and-threading)). The Go binding serializes the calls of one compositor. For more throughput, open one compositor for each worker.

A tile is raw MLT, with no compression. Add gzip in the HTTP layer if your clients accept it. A tile with no data gives the status 204.

## Run the server and check it

```sh
go mod init example.com/chartserver
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=/path/to/tile57/bindings/go
go run .
```

The `replace` line points to a checkout of tile57 with a build of `libtile57.a` ([Bindings](bindings.md)). In another terminal:

```console
$ curl -s -o /dev/null -w "%{http_code} %{size_download}\n" localhost:8080/tiles/14/4711/6263
200 97154
$ curl -s -o /dev/null -w "%{http_code}\n" localhost:8080/tiles/14/0/0
204
```

## Show the map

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

Open `http://localhost:8080/`.

> [!NOTE]
> `tile57 style` writes no `encoding` option, so the page adds it. `tile57_style_template` of the C API sets it from its `tile_encoding` argument.

## Change the mariner settings

The style has the mariner settings in it. To change them, make a new style:

- In C, `tile57_style_build` makes a style from a template and a `tile57_mariner`, and `tile57_style_diff` gives the changes between two settings.
- In the browser, the style engine of `bindings/js` (`zig build wasm`) runs `tile57_style_build` as WebAssembly.

The tiles do not change: they have the color tokens and the fields that the style reads ([Tile schema](../tile-schema.md)).
