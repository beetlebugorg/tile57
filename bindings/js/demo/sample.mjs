// The charts that this site passes on: the sample harbor. All that the page
// fetches of them is here, so another source of charts changes this file only.
// The docs workflow stages the files; a local page can lack them.

import { agreementText } from "./agreement.mjs";

const get = (name) => fetch(`./${name}`).then((r) => (r.ok ? r : null)).catch(() => null);

/** What a person sees before the charts load: { agreement, day }, or null when
 * this site has no sample. NOAA's agreement must be beside it. `day` is when
 * the site got the charts, or null. */
export async function findSample() {
  const there = await fetch("./sample.zip", { method: "HEAD" }).then((r) => r.ok, () => false);
  if (!there) return null;
  const agreement = agreementText((await (await get("USERAGREEMENT.TXT"))?.text()) ?? "");
  if (!agreement) { console.warn("No sample harbor: USERAGREEMENT.TXT of NOAA is not beside sample.zip."); return null; }
  const day = await get("charts.json").then((r) => r?.json()).then((j) => j?.fetched ?? null).catch(() => null);
  return { agreement, day };
}

/** The charts, as files to import. Call it only after "I agree". */
export async function fetchSample() {
  const r = await get("sample.zip");
  if (!r) throw new Error("the sample charts did not load");
  return [new File([await r.blob()], "sample.zip")];
}
