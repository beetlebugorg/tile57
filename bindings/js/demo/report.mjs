// What a chart lacks, from the report that its bake wrote in the archive
// (Tile57.chartReport).

const WITHDRAWN = "the producer withdrew the chart";

/** True when the producer withdrew the chart. The engine composes no such
 * chart with others. The library keeps only the line of `lacking`. */
export const isWithdrawn = (info) => info?.lacks === WITHDRAWN;

/** What a baked chart lacks, as one line, or "" for a complete chart. */
export function lacking(report) {
  const src = report?.charts?.[0]?.source;
  if (!src) return "the archive does not say which updates are in it";
  if (src.cancelled) return WITHDRAWN;
  const u = src.unused.find((x) => x.reason !== "in_base");
  if (u) return `${u.file}: ${u.text}`;
  if (src.missingRecords) return `the file is cut: ${src.missingRecords} records are missing`;
  if (!src.looked) return "nothing looked for its updates";
  return report.complete && src.complete ? "" : "the chart is not complete";
}

/** A list of lines for a message: the first `max`, and the count of the rest. */
export function shortList(lines, max = 2) {
  return lines.slice(0, max).join("; ") + (lines.length > max ? ` (+${lines.length - max} more)` : "");
}

/** The charts of the library that lack something, a line for each. A chart
 * of an older library has no `lacks` in its info: its bake said nothing. */
export function lackingCharts(catalog) {
  return catalog.map(({ name, info }) => [name, info?.lacks ?? lacking(null)])
    .filter(([, lacks]) => lacks).map(([name, lacks]) => `${name}: ${lacks}`);
}

/** The count of the library. A withdrawn chart is never one of the charts. */
export function countLine(catalog) {
  const gone = catalog.filter((c) => isWithdrawn(c.info)).length, n = catalog.length - gone;
  return `${n} chart${n === 1 ? "" : "s"} in the library` + (gone ? `, and ${gone} withdrawn` : "");
}

/** What a person must know of the places with no chart on the screen, as
 * sentences. It takes what ChartStore.viewLacks returns. A withdrawn chart
 * often has a new one with another name, so the sentence about it goes on with
 * where to look: { noaa: "…" } is a link to the charts of NOAA. */
export function lacksParts({ gray, withdrawn, broken, left }) {
  const n = withdrawn.length, out = [];
  if (gray) out.push("Your library has no chart where you see dashes.");
  if (n) {
    out.push(n === 1 ? "An old chart here is withdrawn." : `${n} old charts here are withdrawn.`);
    const look = `Look for ${n === 1 ? "a new one" : "new ones"}`;
    // The names of NOAA's charts begin with US.
    out.push(withdrawn.every((name) => name.startsWith("US")) ? { noaa: `${look} at NOAA.` } : `${look}.`);
  }
  if (broken.length) out.push(`${shortList(broken)} did not open.`);
  if (left) out.push(`Zoom in to see ${left} more chart${left === 1 ? "" : "s"}.`);
  return out;
}

/** The same as one line of text, or "". */
export const lacksLine = (lacks) => lacksParts(lacks).map((p) => p.noaa ?? p).join(" ");
