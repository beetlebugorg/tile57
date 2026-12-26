# Serve tiles to a web map

This guide puts a chart on a web page with MapLibre GL JS. A person can zoom, change between day, dusk, and night, and click a buoy to read its name. A small server in Go makes the tiles from your charts. A server in C makes the same calls (`tile57_compose_tree` and `tile57_compose_tile`).

You need Git, Zig, Go 1.23 or later, and a C compiler, because the [Go binding](bindings.md) uses cgo.

The [live demo](https://beetlebug.org/tile57/demo/) uses another way: the full engine runs in the browser as WebAssembly, and draws with WebGPU ([WebAssembly](../wasm.md)).

## Build tile57

Use the program and the library of one checkout. The program of the release 0.4.0 does not fit this guide: its style gives ground with no chart the color of deep water, and it has no pattern sheet.

[Build from source](../installation.md#build-from-source) tells how to get Zig. Then:

```sh
git clone --recurse-submodules https://github.com/beetlebugorg/tile57.git
(cd tile57 && zig build)
mkdir chartsite && cd chartsite
export PATH="$PWD/../tile57/zig-out/bin:$PATH"
```

The first build took 6.5 minutes on a virtual machine with 4 x86-64 cores (December 25, 2026). The rest of the guide runs in the folder `chartsite`.

## Bake the charts

The sample chart of the repository is the harbor of Annapolis:

```sh
cp ../tile57/bindings/go/testdata/US5MD1MC.000 .
tile57 bake US5MD1MC.000 -o out
```

## Write the styles and their assets

The folder `web` has the files that the server sends with no change. Each palette needs its own style and its own symbols:

```sh
url=http://localhost:8080
tile57 emit-glyphs -o web/glyphs
for s in day dusk night; do
    tile57 sprite-mln --css ${s}SvgStyle.css -o web/assets/$s
    tile57 style --scheme $s --soundings \
        --source-tiles "$url/tiles/{z}/{x}/{y}" \
        --sprite $url/assets/$s/sprite-mln \
        --glyphs "$url/glyphs/{fontstack}/{range}.pbf" \
        -o web/style-$s.json
done
tile57 cells US5MD1MC.000 > web/charts.json
```

`charts.json` has the edition and the issue date of each chart, and the page shows them. `url` is the address that the browser of a visitor uses. For a real site, set it to the public address and write the styles again.

`--css` sets the colors of the symbols. Without it they have the day colors, which are too bright for a dark bridge. `--soundings` shows the depth numbers, which are off by default. The page must build their images ([Write the page](#write-the-page)).

`tile57 sprite-mln` writes two sheets: the symbols (`sprite-mln`) and the area fill patterns (`sprite-mln-pat`). The style names both in its sprite array. The style has a vector source `chart` with the tile URL and the zooms 9 to 16 (`--minzoom` and `--maxzoom` change them). Below the lowest zoom, the map is empty.

The first layer, `background`, fills the map with the gray for no data (the color token `NODTA`). You see it where no chart gives a depth or land. The background is opaque. With a sprite, a second background layer, `background-pattern`, lays the dashes of the pattern NODATA03 on the gray, as S-52 asks. To show another source where no chart is, such as satellite pictures, add its layer directly above `background-pattern`. The area fills of the chart cover it.

## Write the tile server

`main.go`:

```go
package main

import (
	"bytes"
	"compress/gzip"
	"fmt"
	"hash/crc32"
	"log"
	"net/http"
	"strings"
	"time"

	tile57 "github.com/beetlebugorg/tile57/bindings/go"
)

func main() {
	tile57.Warmup()
	c, err := tile57.OpenComposeTree("out")
	if err != nil {
		log.Fatal(err)
	}
	defer c.Close()
	// MapLibre draws each tile 512 pixels wide. This sets the distance of the
	// symbols along a line, such as the anchors of an anchorage.
	c.SetPxPerTile(512)

	// GET /tiles/Z/X/Y gives one composed MLT tile.
	http.HandleFunc("GET /tiles/{z}/{x}/{y}", func(w http.ResponseWriter, r *http.Request) {
		var z uint8
		var x, y uint32
		if _, err := fmt.Sscan(r.PathValue("z")+" "+r.PathValue("x")+" "+r.PathValue("y"), &z, &x, &y); err != nil {
			http.Error(w, "bad tile address", http.StatusBadRequest)
			return
		}
		tile, _, err := c.Tile(z, x, y)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		h := w.Header()
		h.Set("Cache-Control", "public, max-age=3600")
		if len(tile) == 0 {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		h.Set("Content-Type", "application/vnd.maplibre-tile")
		h.Set("ETag", fmt.Sprintf(`W/"%x-%x"`, len(tile), crc32.ChecksumIEEE(tile)))
		h.Set("Vary", "Accept-Encoding")
		if strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			var b bytes.Buffer
			gz := gzip.NewWriter(&b)
			gz.Write(tile)
			gz.Close()
			tile = b.Bytes()
			h.Set("Content-Encoding", "gzip")
		}
		// ServeContent answers 304 when the browser has this tile.
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(tile))
	})
	// The page, the styles, and the assets.
	http.Handle("/", http.FileServer(http.Dir("web")))
	log.Println("http://localhost:8080/")
	log.Fatal(http.ListenAndServe("localhost:8080", nil))
}
```

The compositor is not safe for calls from more than one thread at a time ([Use the C API](../c-api.md#lifetime-and-threading)). The Go binding serializes the calls of one compositor. For more throughput, open one compositor for each worker.

A tile with no data gives the status 204.

## Write the page

`web/index.html`:

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Annapolis</title>
  <link rel="stylesheet" href="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.css">
  <script src="https://unpkg.com/maplibre-gl@5/dist/maplibre-gl.js"></script>
  <style>
    html, body { margin: 0; height: 100%; font: 14px sans-serif; }
    body { display: flex; flex-direction: column; }
    header { display: flex; gap: 1em; align-items: center; padding: 6px 10px; background: #222; color: #eee; }
    #map { flex: 1; }
    .dusk .maplibregl-popup-content, .night .maplibregl-popup-content,
    .dusk .maplibregl-ctrl, .night .maplibregl-ctrl { background: #222; color: #999; }
  </style>
</head>
<body>
<header>
  <strong>Not for navigation.</strong>
  <label>Colors <select id="scheme"><option>day<option>dusk<option>night</select></label>
</header>
<div id="map"></div>
<script>
  // The tiles are MLT. MapLibre GL JS 5.12 and later decodes MLT with this option.
  async function loadStyle(scheme) {
    const style = await (await fetch(`style-${scheme}.json`)).json();
    style.sources.chart.encoding = "mlt";
    style.sources.chart.attribution = "Charts: NOAA ENC, drawn by tile57. Not for navigation.";
    return style;
  }

  // The object classes of S-57 for buoys.
  const buoys = {
    BOYLAT: "Lateral buoy", BOYCAR: "Cardinal buoy", BOYSPP: "Special purpose buoy",
    BOYSAW: "Safe water buoy", BOYISD: "Isolated danger buoy", BOYINB: "Installation buoy",
  };
  const colors = { 1: "white", 2: "black", 3: "red", 4: "green", 5: "blue", 6: "yellow", 11: "orange" };

  // The edition and the date of each chart, from "tile57 cells".
  const charts = {};
  fetch("charts.json").then((r) => r.json()).then((list) => { for (const c of list) charts[c.name] = c; });

  loadStyle("day").then((style) => {
    const map = new maplibregl.Map({
      container: "map", style, center: [-76.48, 38.974], zoom: 14, hash: true,
      attributionControl: { compact: false },
    });
    map.addControl(new maplibregl.NavigationControl());
    // "diff: false" drops the images of the old palette, so no day number stays on a night chart.
    document.getElementById("scheme").onchange = async (e) => {
      const scheme = e.target.value;
      document.body.className = scheme;
      const style = await loadStyle(scheme);
      // A second choice can come while the file loads: then the later one counts.
      if (scheme === e.target.value) map.setStyle(style, { diff: false });
    };

    // A depth number is one image for each digit, with a name such as "SOUNDS13,SOUNDS53".
    // The page puts the images on each other, center on center.
    map.on("styleimagemissing", ({ id }) => {
      const parts = id.split(",").map((name) => map.getImage(name));
      if (parts.length < 2 || parts.some((p) => !p)) return;
      const width = Math.max(...parts.map((p) => p.data.width));
      const height = Math.max(...parts.map((p) => p.data.height));
      const data = new Uint8Array(width * height * 4);
      for (const { data: p } of parts) {
        const left = (width - p.width) >> 1, top = (height - p.height) >> 1;
        for (let i = 0; i < p.width * p.height; i++) {
          const to = ((top + Math.floor(i / p.width)) * width + left + (i % p.width)) * 4;
          if (p.data[i * 4 + 3] > data[to + 3]) data.set(p.data.subarray(i * 4, i * 4 + 4), to);
        }
      }
      map.addImage(id, { width, height, data }, { pixelRatio: parts[0].pixelRatio });
    });

    // The buoys within 8 pixels of a point of the screen.
    const buoysAt = ({ x, y }) => map.queryRenderedFeatures([[x - 8, y - 8], [x + 8, y + 8]])
      .filter((f) => f.sourceLayer === "point_symbols" && buoys[f.properties.class]);

    map.on("mousemove", (e) => { map.getCanvas().style.cursor = buoysAt(e.point).length ? "pointer" : ""; });
    map.on("click", (e) => {
      const [f] = buoysAt(e.point);
      if (!f) return;
      const s57 = JSON.parse(f.properties.s57);
      const color = (s57.COLOUR || "").split(",").map((c) => colors[c] || c).join(", ");
      const c = charts[f.properties.cell] || {};
      const text = document.createElement("div");
      text.innerText = `${s57.OBJNAM || "No name"}\n${buoys[f.properties.class]}, ${color}\n`
        + `Chart ${f.properties.cell}, edition ${c.edition}, update ${c.update}, ${c.issueDate}`;
      new maplibregl.Popup().setLngLat(f.geometry.coordinates).setDOMContent(text).addTo(map);
    });
  });
</script>
</body>
</html>
```

The tiles have the raw data of the chart: `class` is the object class of S-57, and `s57` is a JSON text of its attributes ([Tile schema](../tile-schema.md#the-fields-of-all-layers)). The two short lists in the page turn the codes of buoys and colors into words. `tile57 style` writes no `encoding` option, so the page adds it.

## Run it

```sh
go mod init example.com/chartsite
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=../tile57/bindings/go
go run .
```

Open `http://localhost:8080/`, and click a green or a red buoy. To check the server alone, in another terminal:

```console
$ curl -s -o /dev/null -w "%{http_code} %{size_download}\n" localhost:8080/tiles/14/4711/6263
200 126066
$ curl -s -o /dev/null -w "%{http_code}\n" localhost:8080/tiles/14/0/0
204
```

The size changes a little with each version of tile57.

## Show many charts as one map

Get the five charts of [Bake an ENC_ROOT](enc-root.md#get-the-charts), with the folder `enc` in `chartsite`. Then bake them to the same folder, and start the server again:

```sh
rm enc/ENC_ROOT/CATALOG.031
tile57 bake enc/ENC_ROOT -o out
tile57 cells enc/ENC_ROOT > web/charts.json
go run .
```

The page and the styles stay the same. The server takes the most detailed chart for each place, so one tile can have parts of many charts.

## Put it on a real site

**Time and size.** On the same machine, the sample chart bakes in 0.7 seconds. Its archive has 1.7 MB. The tile of the check above has 122 KB, and 32 KB with gzip. [Memory and speed](../concepts/performance.md) has the numbers of eight charts. Each style has about 500 KB, and 13 KB with gzip, so let the web server in front of this one compress the JSON files.

**A new edition.** Download the chart again, and bake it to the same folder ([Update one chart](enc-root.md#update-one-chart)). The running server keeps the old chart until you start it again. A browser or a CDN keeps a tile for up to one hour (`max-age=3600`). Then it asks with the `ETag`, and the server sends only the tiles that changed. You purge nothing.

**What the page must say.** tile57 is not a certified navigation product ([Known limitations](../limitations.md)). Keep the line "Not for navigation" in view, and name the source of the charts. Say how old they are too: write `web/charts.json` again after each bake, and the page shows the edition and the date. NOAA charts are in the public domain of the U.S. For the charts of another office, read its license first.

## Change the mariner settings

The style has the mariner settings in it. To change them, make a new style:

- In C, `tile57_style_build` makes a style from a template and a `tile57_mariner`, and `tile57_style_diff` gives the changes between two settings.
- In the browser, the style engine of `bindings/js` (`zig build wasm`) runs `tile57_style_build` as WebAssembly.

The tiles do not change: they have the color tokens and the fields that the style reads ([Tile schema](../tile-schema.md)).
