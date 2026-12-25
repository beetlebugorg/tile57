// What a chart lacks, from the report that its bake wrote in the archive
// (Tile57.chartReport).

/** What a baked chart lacks, as one line, or "" for a complete chart. */
export function lacking(report) {
  const src = report?.charts?.[0]?.source;
  if (!src) return "the archive does not say which updates are in it";
  if (src.cancelled) return "the producer withdrew the chart";
  const u = src.unused.find((x) => !["in_base", "earlier_edition"].includes(x.reason));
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
