// Runs the web build of the symbology view in node, with no page: the
// commands of the engine, the start of the app, and one frame.
//
//   node tools/symbology/test/web-smoke.mjs zig-out/symbology-web [OUT.png]
//
// OUT.png gets the picture of BOYCAN11. The script prints one line for each
// check, and exits with 1 when one fails.

import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";

const [dir, out] = process.argv.slice(2);
if (!dir) { console.error("usage: web-smoke.mjs FOLDER [OUT.png]"); process.exit(2); }
const enc = new TextEncoder(), dec = new TextDecoder();
let failed = 0;
const check = (ok, what) => { console.log(`${ok ? "ok" : "FAIL"}: ${what}`); if (!ok) failed++; };

const bytes = fs.readFileSync(path.join(dir, "ztk.wasm"));
const module = await WebAssembly.compile(bytes);
// Each visitor loads this file, compressed by the server. A new feature of
// ztk or ztcl that no script of the app uses goes into the list of build.zig.
// The page has 4.92 MB since ztk 1.0.0-beta.29, 0.2 MB more than with beta.27.
// The limit comes down again with beetlebugorg/ztk#2619.
const most = 5_000_000, packed = zlib.gzipSync(bytes, { level: 9 }).length;
check(packed <= most, `ztk.wasm is ${packed} bytes compressed, at most ${most}`);
const needs = WebAssembly.Module.imports(module);
const page = fs.readFileSync(path.join(dir, "ztk.js"), "utf8");
check(!needs.some((i) => i.module.startsWith("wasi")), "the module has no WASI import");
const unknown = needs.filter((i) => i.module === "env" && !page.includes(i.name)).map((i) => i.name);
check(unknown.length === 0, `ztk.js knows each import of env ${unknown.join(" ")}`);

let ex, printed = "";
const messages = [];
const imports = {};
for (const i of needs) (imports[i.module] ??= {})[i.name] = () => 0;
Object.assign(imports.env, {
  ztk_now_ms: () => performance.now(),
  ztk_image_decode: () => 3,
  ztk_text_open: () => -1,
  ztk_print: (p, n) => {
    const text = dec.decode(new Uint8Array(ex.memory.buffer, p, n));
    if (text.startsWith("\x01")) messages.push(text.slice(1)); else printed += text;
  },
});
ex = (await WebAssembly.instantiate(module, imports)).exports;

const give = (name, ...parts) => {
  const args = [];
  for (const part of parts) {
    const b = typeof part === "string" ? enc.encode(part) : part;
    const p = ex.ztk_alloc(Math.max(1, b.length));
    new Uint8Array(ex.memory.buffer, p, b.length).set(b);
    args.push(p, b.length);
  }
  return ex[name](...args);
};
const run = (script) => {
  const code = give("ztk_eval", script);
  return { ok: code === 0, result: dec.decode(new Uint8Array(ex.memory.buffer, ex.ztk_result_ptr(), ex.ztk_result_len())) };
};
const expect = (script, test, what) => {
  const t0 = performance.now();
  const r = run(script);
  check(r.ok && test(r.result), `${what} (${(performance.now() - t0).toFixed(0)} ms)${r.ok ? "" : `: ${r.result}`}`);
  return r.result;
};

["InterVariable.ttf", "JetBrainsMonoVariable.ttf"].forEach((name, slot) => {
  const b = fs.readFileSync(path.join(dir, "fonts", name));
  const p = ex.ztk_alloc(b.length);
  new Uint8Array(ex.memory.buffer, p, b.length).set(b);
  ex.ztk_font_set(slot, p, b.length);
});
ex.ztk_time_origin(performance.timeOrigin);
check(ex.ztk_init(1280, 800, 1, false, false, false) !== 0, "ztk_init");
expect("tile57::version", (v) => v !== "", "tile57::version");

const png = Buffer.from(expect("binary encode base64 [tile57::symbology png symbol BOYCAN11 -size {128 128}]",
  (r) => Buffer.from(r, "base64").subarray(1, 4).toString() === "PNG", "tile57::symbology png gives a PNG"), "base64");
if (out) fs.writeFileSync(out, png);
expect("catch {tile57::symbology png symbol BOYCAN11 -size {99999 99999}} m o; dict get $o -errorcode",
  (r) => r === "TILE57 BADARG", "an engine error has its code");
expect("catch {tile57::chart open /etc/hosts} m; set m", (r) => r !== "", "a path of a disk does not open");

// The data files. With no JSPI, a read of a file that is not here gives
// its error code at once.
expect("catch {app::read ground.json} m o; dict get $o -errorcode", (r) => r === "TILE57 PENDING", "app::read of a file that is not here");
check(messages.includes("need ground.json"), "app::read asks the page for the file");
check(give("symbology_file", "ground.json", fs.readFileSync(path.join(dir, "data/ground.json"))) !== 0, "the page gives ground.json");
expect("llength [dict get [app::json decode [app::read ground.json]] items]", (r) => Number(r) > 100, "app::json decode of app::read");
give("symbology_missing", "none.json");
expect("catch {app::read none.json} m; set m", (r) => r.startsWith("no file"), "app::read of a file that the page does not have");

// The rules (Lua) and a chart picture, on the sample chart.
const sample = new URL("../../../bindings/go/testdata/US5MD1MC.000", import.meta.url);
give("symbology_file", "sample.000", fs.readFileSync(sample));
expect("set c [tile57::chart open -bytes [app::read sample.000]]; llength [$c features]", (r) => r === "3289", "a source chart opens from bytes");
expect("set n 0; foreach i [$c features] {if {[llength [$c portray -feature $i]]} {incr n}}; set n", (r) => Number(r) > 3000, "the rules portray its features");
expect("binary encode base64 [$c png -at {-76.485 38.975} -zoom 14 -size {512 512}]", (r) => Buffer.from(r, "base64").length > 10000, "the chart as a PNG");
expect("$c close", () => true, "the chart closes");

// The preferences, the route, and the app.
give("symbology_prefs", '{"layout.split": "55"}');
expect("app::prefs get layout.split", (r) => r === "55", "the preferences of the page");
expect("app::prefs set theme.choice system", (r) => r === "system", "app::prefs set");
check(messages.some((m) => m.startsWith("prefs {") && m.includes('"theme.choice": "system"')), "a change of a preference goes to the page");
expect("app::route #lines/NAVARE51; app::source main.tcl; app::source web.tcl; set ::symbology::errors", (r) => r === "", "the app starts with no error");
expect("list [symbology::state::get tab] [symbology::state::get item]", (r) => r === "lines NAVARE51", "the route of the start");
// The page calls this after each file that it gives (web/symbology.mjs).
expect("symbology::web::arrived ground.json", () => true, "the app hears of a file that arrived");
// The Inspector on the sample chart, with no page: the file comes from here.
give("symbology_file", "US5MD1MC.000", fs.readFileSync(path.join(dir, "data/US5MD1MC.000")));
expect("symbology::web::go #inspector; for {set i 0} {$i < 5} {incr i} {update}; set d [symbology::inspector::shown]; list [dict get $d chart] [dict get $d error] [expr {[llength [dict get $d picks]] > 0}]",
  (r) => r === "US5MD1MC {} 1", "the Inspector opens the sample chart and picks a feature");
expect("symbology::web::go #symbols/BOYCAN11?palette=night; symbology::state::get palette", (r) => r === "night", "a new route of the page");
check(messages.includes("route #symbols/BOYCAN11?palette=night"), "the route goes to the page");
const quads = ex.ztk_frame(1000);
check(quads > 100, `a frame of ${quads} quads`);
check(!/error/i.test(printed), `no error in the output ${printed.trim()}`);
console.log(`memory ${(ex.memory.buffer.byteLength / 2 ** 20).toFixed(0)} MiB, ztk.wasm ${fs.statSync(path.join(dir, "ztk.wasm")).size} bytes`);
process.exit(failed ? 1 : 0);
