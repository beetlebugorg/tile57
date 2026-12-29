// The tests of agreement.mjs: node bindings/js/demo/agreement-test.mjs
import assert from "node:assert/strict";
import { askAgreement, agreementText, hasAgreed, AGREEMENT_CHROME } from "./agreement.mjs";

const store = () => { const m = new Map(); return { getItem: (k) => m.get(k) ?? null, setItem: (k, v) => m.set(k, v) }; };
// As much of a page as the question needs
function page() {
  const box = new EventTarget(), part = {}, day = { textContent: "" }, text = { textContent: "" };
  box.shown = 0;
  box.showModal = () => { box.shown++; };
  box.close = () => box.dispatchEvent(new Event("close"));
  box.querySelector = (s) => part[s] ??= {};
  return { box, day, text, press: (s) => part[s].onclick(), root: { querySelector: (s) => ({ "#agreement": box, "#agreement-day": day, "#agreement-text": text })[s] } };
}

const s = store(), a = page();
let answer = askAgreement(a.root, "words", "2026-12-28", () => s);
assert.equal(a.box.shown, 1);
assert.equal(a.day.textContent, "We got them on 28 December 2026.");
assert.equal(a.text.textContent, "words");
a.press(".no");
assert.equal(await answer, false);
assert.equal(hasAgreed(() => s), false, "a no is not kept");

answer = askAgreement(a.root, "words", null, () => s);
assert.equal(a.day.textContent, "", "no day, no words about it");
a.box.close(); // Esc
assert.equal(await answer, false);

answer = askAgreement(a.root, "words", null, () => s);
a.press(".yes");
assert.equal(await answer, true);
assert.equal(await askAgreement(a.root, "words", null, () => s), true);
assert.equal(a.box.shown, 3, "asked once on each device");

// A browser that refuses its storage asks each time, and still takes a yes.
const refuses = () => { throw new Error("SecurityError"); }, b = page();
answer = askAgreement(b.root, "words", null, refuses);
b.press(".yes");
assert.equal(await answer, true);
assert.equal(hasAgreed(refuses), false);

for (const words of ["not from NOAA", "not official", "ships that must carry charts", "I agree", "before 1940", "agreement-text"])
  assert.ok(AGREEMENT_CHROME.includes(words), words);
for (const words of ["warranty", "liable"]) assert.ok(!AGREEMENT_CHROME.includes(words), `NOAA does not say: ${words}`);

assert.equal(agreementText("USER AGREEMENT \r\n  \nBy using  \n  \n  \n1. One  \n"), "By using\n\n1. One");
assert.equal(agreementText("<!doctype html><title>USER AGREEMENT</title>"), "", "a page for a missing file is no agreement");
assert.equal(agreementText(""), "");
// The site offers its sample only with the agreement beside it, and to look for it loads no chart.
const { findSample } = await import("./sample.mjs");
const site = (files) => {
  const loaded = [];
  globalThis.fetch = async (url, { method = "GET" } = {}) => {
    const name = url.slice(2);
    if (method === "GET") loaded.push(name);
    return new Response(method === "HEAD" ? null : files[name] ?? "", { status: name in files ? 200 : 404 });
  };
  return loaded;
};
const text = "USER AGREEMENT\n\nBy using";
let loaded = site({ "sample.zip": "charts", "USERAGREEMENT.TXT": text, "charts.json": '{"fetched":"2026-12-28"}' });
assert.deepEqual(await findSample(), { agreement: "By using", day: "2026-12-28" });
assert.ok(!loaded.includes("sample.zip"), "no chart loads before the answer");
site({ "sample.zip": "charts", "USERAGREEMENT.TXT": text });
assert.equal((await findSample()).day, null);
site({ "USERAGREEMENT.TXT": text });
assert.equal(await findSample(), null);
const warn = console.warn;
console.warn = () => {};
site({ "sample.zip": "charts" });
assert.equal(await findSample(), null, "no agreement, no sample");
console.warn = warn;
console.log("agreement-test: ok");
