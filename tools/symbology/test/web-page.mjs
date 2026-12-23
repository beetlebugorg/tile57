// Runs the page of the web build in a headless Chromium: the loading
// screen, the start, the theme, the hash, the data files, a picture of the
// engine, and the Inspector. It uses the
// DevTools protocol, so it needs no package.
//
//   node tools/symbology/test/web-page.mjs zig-out/symbology-web [SHOTS]
//
// CHROMIUM is the program of the browser (default chromium). SHOTS is a
// folder for screenshots. The script prints one line for each check, and
// exits with 1 when one fails.

import { spawn } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";

const [dir, shots] = process.argv.slice(2);
if (!dir) { console.error("usage: web-page.mjs FOLDER [SHOTS]"); process.exit(2); }
const root = path.resolve(dir);
let failed = 0;
const check = (ok, what) => { console.log(`${ok ? "ok" : "FAIL"}: ${what}`); if (!ok) failed++; };

// The parent page stands for a page of the docs site.
const PARENT = `<!doctype html><html data-theme="light"><body style="margin:0">
<iframe id="f" src="./index.html" style="display:block;border:0;width:100vw;height:100vh"></iframe></body></html>`;
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json" };
const asked = [];
// The way that the server sends ztk.wasm: "" (the file), slow (compressed,
// in 12 parts, 120 ms apart), or broken (half of the file, then the end of
// the connection).
let way = "";
const sendModule = async (res, file) => {
  const zip = way === "slow", stop = way === "broken";
  const bytes = zip ? zlib.gzipSync(fs.readFileSync(file), { level: 1 }) : fs.readFileSync(file);
  res.writeHead(200, { "content-type": "application/wasm", "content-length": bytes.length, "cache-control": "no-store", ...(zip ? { "content-encoding": "gzip" } : {}) });
  const step = Math.ceil(bytes.length / 12);
  for (let at = 0; at < bytes.length; at += step) {
    if (stop && at > bytes.length / 2) return res.destroy();
    res.write(bytes.subarray(at, at + step));
    await new Promise((r) => setTimeout(r, 120));
  }
  res.end();
};
const server = http.createServer((req, res) => {
  const name = decodeURIComponent(new URL(req.url, "http://x").pathname);
  asked.push(name);
  if (name === "/parent.html") return res.writeHead(200, { "content-type": "text/html" }).end(PARENT);
  if (name === "/cases/probe.bin") return res.writeHead(200).end(Buffer.from([0, 255, 128, 7]));
  const file = path.join(root, path.normalize(name === "/" ? "/index.html" : name));
  if (!file.startsWith(root) || !fs.existsSync(file)) return res.writeHead(404).end();
  if (way && name === "/ztk.wasm") return void sendModule(res, file);
  res.writeHead(200, { "content-type": TYPES[path.extname(file)] ?? "application/octet-stream" });
  fs.createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const base = `http://127.0.0.1:${server.address().port}`;

const profile = fs.mkdtempSync(path.join(os.tmpdir(), "symbology-web-"));
const browser = spawn(process.env.CHROMIUM ?? "chromium", ["--headless", "--no-first-run", "--disable-gpu",
  "--remote-debugging-port=0", `--user-data-dir=${profile}`, "--window-size=1280,800", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
const end = (code) => {
  browser.once("exit", () => { fs.rmSync(profile, { recursive: true, force: true }); process.exit(code); });
  browser.kill();
};
const wsUrl = await new Promise((res, rej) => {
  let text = "";
  browser.stderr.on("data", (d) => { text += d; const m = text.match(/ws:\/\/\S+/); if (m) res(m[0]); });
  browser.on("error", rej);
  browser.on("exit", () => rej(new Error(`the browser ended: ${text}`)));
});
const ws = new WebSocket(wsUrl);
await new Promise((r) => { ws.onopen = r; });
let id = 0;
const waits = new Map(), errors = [];
ws.onmessage = (e) => {
  const m = JSON.parse(e.data);
  if (m.id) { waits.get(m.id)(m); waits.delete(m.id); }
  if (m.method === "Runtime.exceptionThrown") errors.push(m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
};
const cdp = (method, params = {}, sessionId) => new Promise((res, rej) => {
  waits.set(++id, (m) => (m.error ? rej(new Error(`${method}: ${m.error.message}`)) : res(m.result)));
  ws.send(JSON.stringify({ id, method, params, sessionId }));
});

const open = async (url) => {
  const { targetId } = await cdp("Target.createTarget", { url: "about:blank" });
  const { sessionId } = await cdp("Target.attachToTarget", { targetId, flatten: true });
  const send = (m, p) => cdp(m, p, sessionId);
  await send("Page.enable");
  await send("Runtime.enable");
  const js = async (expression) => {
    const r = await send("Runtime.evaluate", { expression: `(async () => { ${expression} })()`, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
    return r.result.value;
  };
  const until = async (expression, ms = 15000) => {
    for (const t0 = Date.now(); Date.now() - t0 < ms; await new Promise((r) => setTimeout(r, 100))) {
      if (await js(`return Boolean(${expression})`).catch(() => false)) return true;
    }
    return false;
  };
  const shot = async (name) => {
    if (!shots) return;
    fs.mkdirSync(shots, { recursive: true });
    const { data } = await send("Page.captureScreenshot", { format: "png" });
    fs.writeFileSync(path.join(shots, name), Buffer.from(data, "base64"));
  };
  await send("Page.navigate", { url });
  return { send, js, until, shot };
};

try {
  // ---- the loading screen ----
  // What the screen shows, one entry for each change of the percent.
  const watch = `(() => { const seen = []; globalThis.seen = seen; const t = setInterval(() => {
    const l = document.getElementById("loading"); if (!l) return seen.length && clearInterval(t);
    const now = [document.getElementById("status").textContent, document.getElementById("bar").getAttribute("aria-valuenow"), document.getElementById("percent").textContent].join("|");
    if (seen.at(-1) !== now) seen.push(now); }, 20); })()`;
  way = "slow";
  let p = await open("about:blank");
  await p.send("Page.addScriptToEvaluateOnNewDocument", { source: watch });
  await p.send("Page.navigate", { url: `${base}/index.html` });
  await p.until("Number(document.getElementById('bar')?.getAttribute('aria-valuenow')) > 30", 60000);
  await p.shot("loading.png");
  check(await p.js("return document.getElementById('status').getAttribute('role') === 'status' && document.getElementById('bar').getAttribute('role') === 'progressbar'"), "the loading screen has a status and a progress bar");
  await p.until("globalThis.symbology && !document.getElementById('loading')", 60000);
  const seen = await p.js("return seen");
  const parts = seen.map((s) => s.split("|")).filter((s) => s[2]).map((s) => Number(s[1]));
  check(parts.length >= 5 && parts.every((n, i) => n <= 100 && (i === 0 || n >= parts[i - 1])) && parts.at(-1) >= 75 && parts[0] < 50,
    `the bar follows the bytes of a compressed module: ${parts.join(" ")}`);
  check(await p.js("const r = document.querySelector('#app canvas').getBoundingClientRect(); return r.left === 0 && r.top === 0 && r.width === innerWidth && r.height === innerHeight"), "the app fills the page after the loading screen");

  way = "broken";
  await p.send("Page.navigate", { url: "about:blank" });
  await p.send("Page.navigate", { url: `${base}/index.html` });
  check(await p.until("document.querySelector('#loading.failed')", 60000), "a broken download gives the error state");
  const said = await p.js("return [document.getElementById('status').textContent, document.getElementById('hint').textContent, document.activeElement.textContent].join(' ')");
  check(said === "The app did not load. The download stopped. Check your connection, and try again. Try again", `the error says what to do: ${said}`);
  await p.shot("loading-error.png");
  way = "";
  await p.js("document.getElementById('retry').click(); return 0");
  check(await p.until("globalThis.symbology && !document.getElementById('loading')", 60000), "Try again starts the app");
  errors.length = 0;

  // ---- the page alone ----
  let t0 = Date.now();
  p = await open(`${base}/index.html#symbols/BOYCAN11`);
  const up = await p.until("globalThis.symbology || document.querySelector('#loading.failed')", 60000);
  const status = await p.js("return document.getElementById('status')?.textContent ?? ''");
  check(up && status === "", `the view starts in ${Date.now() - t0} ms ${status}`);
  const tcl = (page, frame = "globalThis") => async (script) => page.js(`const r = ${frame}.symbology.app.eval(${JSON.stringify(script)}); if (!r.ok) throw new Error(r.result); return r.result;`);
  let run = tcl(p);
  const jspi = await p.js("return typeof WebAssembly.Suspending === 'function'");
  const png = Buffer.from(await run("binary encode base64 [tile57::symbology png symbol BOYCAN11 -size {128 128}]"), "base64");
  check(png.subarray(1, 4).toString() === "PNG", `tile57::symbology png in the browser: ${png.length} bytes`);
  check(await run("symbology::state::get item") === "BOYCAN11", "the hash of the address gives the item");
  check(await run("set ::symbology::errors") === "", "no background error");
  await p.shot("page.png");

  await p.js("location.hash = '#lines/NAVARE51'; return 0");
  check(await p.until("symbology.app.eval('symbology::state::get item').result === 'NAVARE51'"), "a new hash changes the item");
  await run("symbology::state::set palette night");
  check(await p.until("location.hash === '#lines/NAVARE51?palette=night'"), "a setting goes to the hash");
  const steps = await p.js("return history.length");
  await run("symbology::state::set item ACHARE51");
  check(await p.until("location.hash.startsWith('#lines/ACHARE51')") && await p.js("return history.length") === steps + 1, "another item is a step of the history");
  await p.js("history.back(); return 0");
  check(await p.until("symbology.app.eval('symbology::state::get item').result === 'NAVARE51'"), "the back button shows the item before");

  const bytes = await p.js("const r = await symbology.app.evalAsync('binary encode hex [app::read probe.bin]'); return r.result");
  check(jspi ? bytes === "00ff8007" : true, `app::read waits for a file of the cases (JSPI ${jspi}): ${bytes}`);
  await run("app::prefs set test.key 7");
  check((await p.js("return localStorage.getItem('tile57-symbology')")).includes('"test.key": "7"'), "the preferences are in localStorage");

  await p.js("localStorage.setItem('beetlebug-theme', 'dark'); return 0");
  await p.send("Page.navigate", { url: `${base}/index.html` });
  await p.until("globalThis.symbology", 60000);
  check(await run("app::theme") === "dark", "the stored choice of the docs site gives the dark scheme");
  await p.js("localStorage.removeItem('beetlebug-theme'); return 0");

  // ---- the Lab ----
  await p.send("Emulation.setDeviceMetricsOverride", { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false });
  await p.send("Page.navigate", { url: "about:blank" });
  await p.send("Page.navigate", { url: `${base}/index.html#lab/BCNCAR` });
  await p.until("globalThis.symbology", 60000);
  const text = "symbology.app.eval('symbology::lab::EffectText BCNCAR CATCAM').result";
  check(await p.until(`/simplified symbols/.test(${text})`, 60000), `the Lab says when an attribute changes the drawing: ${await p.js(`return ${text}`)}`);
  await p.shot("lab.png");
  await run("symbology::browse::CopyLink");
  check((await run("clipboard get")).startsWith(`${base}/index.html#lab/BCNCAR`), `Copy link gives the full address: ${await run("clipboard get")}`);
  check(await run("set ::symbology::errors") === "", "no background error in the Lab");

  // ---- the Inspector ----
  await p.send("Page.navigate", { url: "about:blank" });
  await p.send("Page.navigate", { url: `${base}/index.html#inspector` });
  await p.until("globalThis.symbology && !document.getElementById('loading')", 60000);
  const shows = async () => JSON.parse(await run(`set d [symbology::inspector::shown]; format {{"chart":"%s","zoom":%s,"picked":"%s","picks":%d}} [dict get $d chart] [expr {[lindex [dict get $d view] 2] + 0}] [dict get $d picked] [llength [dict get $d picks]]`));
  check(await p.until("Number(symbology.app.eval('llength [dict get [symbology::inspector::shown] picks]').result) > 0", 60000), "the Inspector opens a chart and picks a feature");
  await p.shot("inspector.png");
  const one = await shows();
  check(/^#inspector\/US\w+@-?[\d.]+,-?[\d.]+,[\d.]+$/.test(await p.js("return location.hash")), `the address has the chart and the view: ${await p.js("return location.hash")}`);
  const [x, y] = (await run("set c .body.detail.insp.well.c; list [expr {[winfo rootx $c] - [winfo rootx .] + 130}] [expr {[winfo rooty $c] - [winfo rooty .] + 90}]")).split(" ").map(Number);
  const mouse = (type, more = {}) => p.send("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1, ...more });
  await mouse("mousePressed");
  await mouse("mouseReleased");
  const picked = "symbology.app.eval('dict get [symbology::inspector::shown] picked').result";
  check(await p.until(`${picked} !== ${JSON.stringify(one.picked)}`), `a click picks another place: ${await p.js(`return ${picked}`)}`);
  // ztk takes the first wheel event of a page as the start of a scroll, so
  // a wheel has two.
  for (let i = 0; i < 2; i++) {
    await p.send("Input.dispatchMouseEvent", { type: "mouseWheel", x, y, deltaX: 0, deltaY: -120 });
    await new Promise((r) => setTimeout(r, 600));
  }
  await p.until(`Number(location.hash.split(",").at(-1)) > ${one.zoom}`);
  check((await shows()).zoom > one.zoom, `the wheel zooms: ${one.zoom} to ${(await shows()).zoom}`);
  await run("symbology::inspector::go -76.4735 38.972 14");
  await p.until("location.hash.endsWith(',14')");
  await p.send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 5 });
  const still = (await shows()).picked;
  const fingers = (type, d) => p.send("Input.dispatchTouchEvent", { type, touchPoints: d === null ? [] : [{ x: x + 60, y, id: 1 }, { x: x + 60 + d, y, id: 2 }].slice(0, d ? 2 : 1) });
  await fingers("touchStart", 0);
  await fingers("touchStart", 60);
  for (const d of [80, 100, 120]) await fingers("touchMove", d);
  await fingers("touchEnd", null);
  check(await p.until("location.hash.endsWith(',15')"), `two fingers zoom by their distance: ${await p.js("return location.hash")}`);
  check((await shows()).picked === still, "a pinch does not pick");
  await run(`symbology::web::picked picked/none.000`);
  check(await p.until("symbology.app.eval('winfo viewable .notice').result === '1'"), "a chart file that is not there gives a message");
  check(await run("set ::symbology::errors") === "", "no background error in the Inspector");

  // ---- in a frame of the docs site ----
  p = await open(`${base}/parent.html#symbols/BCNCAR01`);
  const frame = "document.getElementById('f').contentWindow";
  check(await p.until(`${frame}.symbology`, 60000), "the view starts in a frame");
  run = tcl(p, frame);
  check(await run("symbology::state::get item") === "BCNCAR01", "the hash of the parent page gives the item");
  check(await run("app::theme") === "light", "data-theme of the parent page gives the light scheme");
  await p.js("document.documentElement.dataset.theme = 'dark'; return 0");
  check(await p.until(`${frame}.symbology.app.eval('app::theme').result === 'dark'`), "a change of data-theme changes the scheme");
  check(await run("symbology::state::get scheme") === "dark", "the state of the app has the new scheme");
  await run("symbology::state::set item BOYCAN11");
  check(await p.until("location.hash === '#symbols/BOYCAN11'"), "the route goes to the hash of the parent page");
  await new Promise((r) => setTimeout(r, 500));
  await p.shot("frame-dark.png");
  check(errors.length === 0, `no error of the page ${errors.join(" | ")}`);
  check(!asked.some((n) => /ztcl|webidl/.test(n)), "the page asks for no file that the build does not have");
} catch (e) {
  check(false, e.stack);
}
end(failed ? 1 : 0);
