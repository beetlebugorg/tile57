// The chart store: the CATALOG of every known chart ({name, info}, no open
// handles), the persistent library behind it (OPFS via chart-library.mjs, or
// page memory without OPFS), and the view-windowed RESIDENT set - only the
// charts the current view needs are open in the engine, and a whole district
// on disk stays a handful of charts in memory.

import { ChartLibrary } from "../chart-library.mjs";
import { isWithdrawn, lacking } from "./report.mjs";
import { cam, cssWorld, viewW, viewH, lonLatToWorld, worldToLonLat, scaleDenom } from "./camera.mjs";

// The sample charts that this page had until December 2026.
const OLD_SAMPLE = ["US5MD1MC", "US5MD1MB", "US5MD1MD", "US5MD1LC", "US5MD13M", "US5MD12M", "US4MD1DD", "US3EC08M"];

const NO_MEMORY = /memory/i;
// The engine itself stopped in the middle of a call.
const ENGINE_STOPPED = /unreachable|out of bounds|call stack/i;

// The places of a view that charts cover. The sides of the charts are the lines
// of the grid, each on the next 1/2048 of the view, so a thin strip between two
// charts is a place too. A chart covers all of its bounds here, also a part
// that it leaves empty.
const FINE = 2048;
class Ground {
  constructor(vb, charts) {
    this.vb = vb;
    const xs = new Set([0, FINE]), ys = new Set([0, FINE]);
    for (const { info } of charts) {
      const [x0, y0, x1, y1] = this.at(info);
      xs.add(x0).add(x1); ys.add(y0).add(y1);
    }
    const index = (set) => new Map([...set].sort((a, b) => a - b).map((v, i) => [v, i]));
    this.xs = index(xs); this.ys = index(ys);
    this.lines = [[...this.xs.keys()], [...this.ys.keys()]];
    this.cells = new Uint8Array((xs.size - 1) * (ys.size - 1));
  }
  at({ west, south, east, north }) {
    const v = this.vb;
    const on = (p, from, to) => Math.min(FINE, Math.max(0, Math.round(((p - from) / (to - from)) * FINE)));
    return [on(west, v.west, v.east), on(south, v.south, v.north), on(east, v.west, v.east), on(north, v.south, v.north)];
  }
  /** The part of `box` with no cover yet. With `cover` true, it has one now. */
  open(box, cover = false) {
    const [x0, y0, x1, y1] = this.at(box), wide = this.xs.size - 1, [xl, yl] = this.lines;
    let area = 0;
    for (let y = this.ys.get(y0); y < this.ys.get(y1); y++)
      for (let x = this.xs.get(x0); x < this.xs.get(x1); x++) {
        if (this.cells[y * wide + x]) continue;
        area += (xl[x + 1] - xl[x]) * (yl[y + 1] - yl[y]);
        if (cover) this.cells[y * wide + x] = 1;
      }
    return area;
  }
  full() { return this.cells.every((c) => c === 1); }
}

export class ChartStore {
  /** `rpc` is the primary engine worker's RPC; `margin` the scene prefetch
   * factor (selection covers the same box the scene request does). */
  constructor(rpc, { margin = 1.6, maxOpen = 128 } = {}) {
    this.rpc = rpc;
    this.margin = margin;
    this.maxOpen = maxOpen;
    this.room = maxOpen; // what fits into the memory here: less after a shortage
    this.catalog = []; // {name, info}
    this.library = null;
    this.sessionStore = new Map(); // archives of this visit, as blobs: the sample, or all without OPFS
    this.auxSession = new Map(); // aux files of this visit, in the same way
    this.openMap = new Map(); // name -> engine chart handle (the resident set)
    this.lastUsed = new Map(); // name -> viewSeq, for eviction
    this.compose = 0;
    this.composeKey = null;
    this.broken = new Map(); // name -> why, a chart that does not open in this visit
    this.stale = []; // handles of charts that another one replaced
    this.viewSeq = 0;
    this.storedBytes = 0;
  }

  async openLibrary() {
    this.library = await ChartLibrary.open();
    if (this.library) this.storedBytes = await this.library.usage();
    return this.library != null;
  }

  /** Catalog the stored library (metadata sidecars only - no archive opens).
   * Archives saved before metadata rode along are indexed once through the
   * engine; `onProgress(done, total)` reports that backfill. */
  async loadSaved(onProgress) {
    if (!this.library) return [];
    const saved = await this.library.list();
    const legacy = saved.filter((c) => !c.info);
    let n = 0;
    for (const c of legacy) {
      onProgress?.(++n, legacy.length);
      const bytes = await this.library.get(c.name);
      if (!bytes) continue;
      try {
        const { handle, info, report } = await this.rpc("openChartBytes", { bytes }, [bytes.buffer]);
        await this.rpc("closeChart", { handle });
        c.info = { ...info, lacks: lacking(report) };
        await this.library.putInfo(c.name, c.info);
      } catch (e) {
        console.warn(`library index ${c.name}:`, e);
      }
    }
    for (const c of await this.dropOldSample(saved)) if (c.info) this.catalog.push(c);
    return this.catalog;
  }

  /** Before December 2026 the page saved its sample charts, and they never got
   * an update. A library with just these charts is that sample: it goes, and
   * the page offers the sample of today. Any other library stays as it is. */
  async dropOldSample(saved) {
    if (saved.length !== OLD_SAMPLE.length || !saved.every((c) => OLD_SAMPLE.includes(c.name))) return saved;
    for (const c of saved) await this.library.remove(c.name);
    await this.refreshUsage();
    return [];
  }

  /** True when the chart is here. One that is here for this visit only does not
   * count for a chart to `keep`: the kept one takes its place. */
  has(name, keep = false) {
    return this.catalog.some((c) => c.name === name && !(keep && c.visit));
  }

  /** Take a chart of this visit away. Its engine handle closes with the next
   * view, after the compositor that may still read it. */
  forget(name) {
    this.catalog = this.catalog.filter((c) => c.name !== name);
    this.sessionStore.delete(name);
    this.broken.delete(name);
    if (this.openMap.has(name)) this.stale.push(this.openMap.get(name));
    this.openMap.delete(name);
    this.composeKey = null;
  }

  /** Catalog a freshly baked chart, and save it when `keep` is true. A chart
   * that is not kept is here for this visit only. Consumes `archive`'s buffer. */
  async register(name, archive, info, keep = true) {
    if (this.has(name, keep)) return null;
    this.forget(name);
    if (this.library && keep) {
      await this.library.put(name, archive, info).catch((e) => console.warn(`library save ${name}:`, e));
    } else this.sessionStore.set(name, new Blob([archive])); // the browser can hold it outside the page
    this.storedBytes += archive.length;
    const entry = { name, info, visit: !keep };
    this.catalog.push(entry);
    return entry;
  }

  async refreshUsage() {
    if (this.library) this.storedBytes = await this.library.usage();
  }

  async clear() {
    if (this.library) await this.library.clear();
    this.sessionStore.clear();
    this.auxSession.clear();
  }

  /** Store an aux file (TXTDSC text, PICREP pictures) for a chart. */
  async putAux(stem, name, bytes, keep = true) {
    try {
      if (this.library && keep) await this.library.putAux(stem, name, bytes);
      else this.auxSession.set(`${stem}/${name}`, bytes);
    } catch (e) {
      console.warn(`aux save ${stem}/${name}:`, e);
    }
  }
  /** An aux file's bytes, or null. */
  async getAux(stem, name) {
    return this.auxSession.get(`${stem}/${name}`) ?? (await this.library?.getAux(stem, name)) ?? null;
  }

  async archiveBytes(name) {
    const b = this.sessionStore.get(name);
    if (b) return new Uint8Array(await b.arrayBuffer());
    return this.library ? this.library.get(name) : null;
  }

  // The box the scene request covers: the rotated viewport's bounding box,
  // inflated by the prefetch margin - a chart is resident before the scene
  // needs it.
  viewBounds(margin = this.margin) {
    const s = cssWorld();
    const [cx, cy] = lonLatToWorld(cam.lon, cam.lat);
    const c = Math.abs(Math.cos(cam.rot)), sn = Math.abs(Math.sin(cam.rot));
    const hw = ((viewW() * c + viewH() * sn) * margin) / 2 / s;
    const hh = ((viewW() * sn + viewH() * c) * margin) / 2 / s;
    const [west, north] = worldToLonLat(cx - hw, Math.max(0.0001, cy - hh));
    const [east, south] = worldToLonLat(cx + hw, Math.min(0.9999, cy + hh));
    return { west, south, east, north };
  }

  /** The charts of the library that lie in the view, withdrawn ones too. */
  chartsInView(vb = this.viewBounds()) {
    return this.catalog.filter(({ info }) => info?.hasBounds
      && info.west < vb.east && info.east > vb.west
      && info.south < vb.north && info.north > vb.south);
  }

  /** The charts of the view that can be drawn. A withdrawn chart is one of
   * them only as the one chart of the library: the engine draws it alone, with
   * its marks, and refuses to compose a set of withdrawn charts. */
  drawable(vb) {
    return this.chartsInView(vb)
      .filter((c) => !this.broken.has(c.name) && (this.catalog.length === 1 || !isWithdrawn(c.info)));
  }

  /** The charts to draw: at most `room` of the drawable ones. */
  selectCharts() {
    const denom = scaleDenom(cam.zoom, cam.lat);
    const vb = this.viewBounds();
    // g > 0: the chart is more GENERAL than the view's scale. Suitable charts
    // first, most general leading: generals cover the view in the fewest cells
    // (the engine's partition gives detailed charts precedence on overlap).
    // Then the out-of-window charts, nearest the view's scale first.
    const scored = this.drawable(vb).map((c) => ({ c, g: Math.log2((c.info.nativeScale || denom) / denom) }));
    const inWin = scored.filter((sc) => Math.abs(sc.g) <= 3.5).sort((a, b) => b.g - a.g);
    const outWin = scored.filter((sc) => Math.abs(sc.g) > 3.5).sort((a, b) => Math.abs(a.g) - Math.abs(b.g));
    const order = inWin.concat(outWin).map((sc) => sc.c);
    if (order.length <= this.room) return order;
    // Over the cap, a chart that covers a place no earlier one covers goes
    // before each chart that only adds detail. When even these are too many,
    // in a view of a whole coast, the largest places go first.
    const ground = new Ground(vb, order);
    const fills = [], adds = [];
    for (const c of order) {
      const area = ground.open(c.info, true);
      if (area) fills.push({ c, area }); else adds.push(c);
    }
    if (fills.length > this.room) fills.sort((a, b) => b.area - a.area);
    return fills.map((f) => f.c).concat(adds).slice(0, this.room);
  }

  /** What the screen lacks: `gray` is true when no chart that can be drawn
   * covers some of it, `withdrawn` and `broken` name the charts of those places
   * that are not drawn, and `left` counts the charts that the cap leaves out. */
  viewLacks() {
    const vb = this.viewBounds(1);
    const can = this.drawable(vb), drawn = new Set(this.selectCharts());
    const all = this.chartsInView(vb), ground = new Ground(vb, all);
    for (const c of can) ground.open(c.info, true);
    const missed = all.filter((c) => !can.includes(c) && ground.open(c.info) > 0);
    return {
      gray: !ground.full(),
      withdrawn: missed.filter((c) => isWithdrawn(c.info)).map((c) => c.name),
      broken: missed.filter((c) => !isWithdrawn(c.info)).map((c) => c.name),
      left: can.filter((c) => !drawn.has(c)).length,
    };
  }

  /** Close the charts that were used longest ago, until the charts of `sel` can
   * open in the room. It runs before they open, so the memory of a phone
   * never holds two full sets. */
  makeRoom(sel) {
    const names = new Set(sel.map((c) => c.name));
    const victims = [...this.openMap.keys()].filter((n) => !names.has(n))
      .sort((a, b) => (this.lastUsed.get(a) || 0) - (this.lastUsed.get(b) || 0));
    for (const n of victims.slice(0, Math.max(0, names.size + victims.length - this.room))) {
      this.rpc("closeChart", { handle: this.openMap.get(n) }).catch(() => {});
      this.openMap.delete(n);
    }
  }

  /** After a shortage of memory: half as many charts from now on. It returns
   * false when even one chart has no room, and then the next view tries all. */
  takeLess() {
    const less = Math.floor(Math.min(this.room, Math.max(2, this.openMap.size)) / 2);
    this.room = less || this.maxOpen;
    this.composeKey = null;
    return less > 0;
  }

  /** Make the view's charts resident and composed; evict beyond the cap. When
   * the memory is full, it takes half as many charts and tries again.
   * Returns {compose, chart} - one nonzero when anything covers the view. */
  async ensureView() {
    for (;;) {
      try {
        return await this.openView();
      } catch (e) {
        if (!NO_MEMORY.test(e.message) || !this.takeLess()) throw e;
      }
    }
  }

  async openView() {
    let sel = this.selectCharts();
    this.viewSeq++;
    const keyOf = (list) => list.map((c) => c.name).sort().join(",");
    const key = keyOf(sel);
    if (key !== this.composeKey) {
      if (this.compose) {
        await this.rpc("composeClose", { handle: this.compose });
        this.compose = 0;
      }
      // No set is composed from here on. An error below leaves the key empty,
      // so the next view composes again, also the view of before.
      this.composeKey = null;
      for (const handle of this.stale.splice(0)) this.rpc("closeChart", { handle }).catch(() => {});
      this.makeRoom(sel);
      // A chart that does not open gives its place to the next one, and
      // `broken` says why. When the memory is full, no chart is at fault.
      const stopped = []; // the charts at which the engine stopped, in a row
      for (let again = true; again;) {
        again = false;
        for (const c of sel) {
          if (this.openMap.has(c.name)) continue;
          const bytes = await this.archiveBytes(c.name);
          try {
            if (!bytes) throw new Error("its file is not in the library");
            const { handle } = await this.rpc("openChartBytes", { bytes }, [bytes.buffer]);
            this.openMap.set(c.name, handle);
            stopped.length = 0;
          } catch (e) {
            if (NO_MEMORY.test(e.message)) throw e;
            this.broken.set(c.name, e.message);
            if (ENGINE_STOPPED.test(e.message) && stopped.push(c.name) === 3) {
              // Three in a row: the engine is broken, and not the charts.
              for (const name of stopped) this.broken.delete(name);
              throw e;
            }
            again = true;
          }
        }
        if (again) sel = this.selectCharts();
      }
      const handles = sel.map((c) => this.openMap.get(c.name)).filter((h) => h !== undefined);
      this.compose = handles.length > 1 ? await this.rpc("composeOpen", { handles }) : 0;
      this.composeKey = keyOf(sel);
    }
    for (const c of sel) this.lastUsed.set(c.name, this.viewSeq);
    const sole = sel.length === 1 ? (this.openMap.get(sel[0].name) ?? 0) : 0;
    return { compose: this.compose, chart: this.compose ? 0 : sole };
  }
}
