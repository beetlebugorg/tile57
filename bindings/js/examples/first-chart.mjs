// Draw a first chart: print the name and the scale of an ENC chart, draw it by
// day and by night, and ask what is at one point.
//
// usage: node first-chart.mjs CHART.000
//
// It writes day.png and night.png in the current folder. The examples for Go
// and Tcl do the same (docs/docs/guides/bindings.md). The engine comes from
// `zig build wasm-engine -Doptimize=small`.

import { readFileSync, writeFileSync } from "node:fs";
import { basename } from "node:path";
import { createEngine } from "../index.mjs";

// The harbor of Annapolis, and a buoy south of it.
const lon = -76.48, lat = 38.974, zoom = 15;
const buoy = { lon: -76.4725278, lat: 38.9471111, zoom: 16 };
const width = 800, height = 600;

if (process.argv.length !== 3) {
  console.error("usage: node first-chart.mjs CHART.000");
  process.exit(2);
}
const file = process.argv[2];

const { engine, fs } = await createEngine(
  new URL("../../../zig-out/bin/tile57-engine.wasm", import.meta.url));

// The engine sees no file of the disk. Put the chart in its file tree in
// memory, which starts at /enc.
const name = basename(file);
fs.add(name, readFileSync(file));

// Bake the source chart to an archive, and open the archive.
const archive = engine.bakeChartBytes(`/enc/${name}`);
const chart = engine.chartOpenBytes(archive);
try {
  // The report has the name of the chart, and the archive has its scale.
  const report = engine.encReport(`/enc/${name}`);
  console.log(`${report.charts[0].name} 1:${engine.chartGetInfo(chart).nativeScale}`);

  // One picture for the day, and one for the night.
  for (const scheme of ["day", "night"]) {
    const m = engine.marinerDefaults();
    m.scheme = scheme;
    writeFileSync(`${scheme}.png`, engine.chartPng(chart, lon, lat, zoom, width, height, m));
    console.log(`wrote ${scheme}.png`);
  }

  // What is at the buoy? The attributes come as an object.
  for (const f of engine.pick({ chart, ...buoy })) {
    if (f.cls === "BOYLAT") console.log(f.cls, JSON.stringify(f.s57));
  }
} finally {
  // chartClose gives the memory of the engine back.
  engine.chartClose(chart);
}
