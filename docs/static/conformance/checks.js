// Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
//
// The list of all checks. The data is results.json (the format is at the top
// of tools/spec-page.tcl). The address has the state: ?q= &subject= &spec=
// &rule= &cause= &result=. The page of a check is check/ID.html, which
// tools/spec-page.tcl makes. The old address ?check=ID goes there.
//
// The list has one row for each rule. The checks of a rule go in the page
// when its row opens, so the page stays small with thousands of checks. A
// list of MANY checks or less is open from the start.
const MANY = 250;
const $ = (id) => document.getElementById(id);
const el = (tag, attrs, ...kids) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) if (v !== undefined) e.setAttribute(k, v);
  e.append(...kids.filter((k) => k !== null && k !== undefined));
  return e;
};
const num = (n) => n.toLocaleString("en-US");
const many = (n, one, more = `${one}s`) => `${num(n)} ${n === 1 ? one : more}`;
const RESULT = { fail: ["\u2717", "Failed"], open: ["\u2717", "Failed, not decided yet"], error: ["!", "Test error"], purpose: ["\u2260", "Different on purpose"], untested: ["\u2013", "Not tested"], apart: ["\u25cb", "Not for a chart engine"], pass: ["\u2713", "Passed"] };
const ORDER = Object.keys(RESULT);
const BAD = ["fail", "open", "error"];
// The word for a check: a failure is an error of our test, or not decided yet,
// or a fault of tile57. page::shown of tools/spec-page.tcl says the same.
const shown = (c) => c.result !== "fail" ? c.result : { fault: "fail", setup: "error" }[c.because?.kind] || "open";
const mark = (r, n) => el("span", { class: `st ${r}` }, el("span", { "aria-hidden": "true" }, RESULT[r][0]), ` ${n === undefined ? RESULT[r][1] : `${num(n)} ${RESULT[r][1].toLowerCase()}${r === "error" && n !== 1 ? "s" : ""}`}`);
const title = (c) => titles[c.id] || suite(c);
// The title in the suite.
const suite = (c) => c.rows ? `${c.title}, case ${c.row} of ${c.rows}` : c.title;
const tally = (list) => { const t = {}; for (const c of list) t[c.result] = (t[c.result] || 0) + 1; return t; };
const marks = (t) => ORDER.filter((r) => t[r]).flatMap((r) => [mark(r, t[r]), " "]);
const clause = (r) => `${r.spec} ${r.part}, ${r.clause}`;

let data, form, titles = {};
const KEYS = ["q", "subject", "spec", "rule", "cause", "result"];
const state = () => { const p = new URLSearchParams(location.search); return Object.fromEntries([...KEYS, "check"].map((k) => [k, p.get(k) || ""])); };
const address = (s) => { const p = new URLSearchParams(); for (const [k, v] of Object.entries(s)) if (v) p.set(k, v); return p.size ? `checks.html?${p}` : "checks.html"; };
const page = (id) => `check/${encodeURIComponent(id)}.html`;
const link = (s, text, attrs) => el("a", { href: address(s), ...attrs }, text);

function fill(select, any, rows, value) {
  select.replaceChildren(el("option", { value: "" }, any), ...rows.map(([v, t]) => el("option", { value: v }, t)));
  select.value = value;
}

// The clauses that the other filters permit, in the order of their numbers.
const natural = new Intl.Collator("en", { numeric: true });
function clauses(s) {
  const rows = data.rules.filter((r) => (!s.spec || r.spec === s.spec) && (!s.subject || r.subject === s.subject) || r.id === s.rule);
  return rows.sort((a, b) => natural.compare(a.spec, b.spec) || natural.compare(a.part, b.part) || natural.compare(a.clause, b.clause))
    .map((r) => [r.id, `${s.spec ? "" : `${r.spec} `}${r.clause}: ${r.name}`]);
}

function select(s, but) {
  const words = s.q.toLowerCase().split(/\s+/).filter(Boolean);
  return data.checks.filter((c) => {
    const r = c.at;
    return (!s.subject || r.subject === s.subject) && (!s.spec || r.spec === s.spec) && (!s.rule || r.id === s.rule)
      && (!s.cause || c.because?.id === s.cause) && (but === "result" || !s.result || c.result === s.result)
      && words.every((w) => c.text.includes(w));
  });
}

function list(s) {
  document.title = "All checks \u00b7 tile57";
  $("browse").hidden = false;
  fill(form.subject, "All subjects", data.subjects.map((x) => [x.id, x.name]), s.subject);
  fill(form.spec, "All specifications", data.specs.map((x) => [x.id, `${x.id}: ${x.name}`]), s.spec);
  fill(form.rule, "All clauses", clauses(s), s.rule);
  if (form.q.value !== s.q) form.q.value = s.q;
  const free = select(s, "result"), t = tally(free);
  const chip = (r, n) => el("label", { class: `chip ${r}` }, el("input", { type: "radio", name: "result", value: r, ...(s.result === r ? { checked: "" } : {}) }), el("span", {}, r ? mark(r, n) : `All ${num(n)}`));
  const had = document.activeElement?.name === "result";
  $("results").replaceChildren(chip("", free.length), ...ORDER.filter((r) => t[r] || s.result === r).map((r) => chip(r, t[r] || 0)));
  if (had) $("results").querySelector(":checked")?.focus();

  const found = s.result ? free.filter((c) => c.result === s.result) : free;
  const cause = data.causes.find((c) => c.id === s.cause);
  const any = KEYS.some((k) => s[k]);
  $("shown").replaceChildren(`${many(found.length, "check")} of ${num(data.checks.length)}`, cause ? `, with this cause: ${cause.title}` : "", ". ",
    any ? link({}, "Clear the filters") : "");
  const groups = new Map();
  for (const c of found) groups.has(c.at) ? groups.get(c.at).push(c) : groups.set(c.at, [c]);
  // The failures that matter for safety first, then the other faults of
  // tile57, then the failures of the test program.
  const bad = (cs) => cs.reduce((n, c) => !BAD.includes(c.result) ? n : n + (c.because?.safety ? 1e8 : c.result === "fail" ? 1e4 : 1), 0);
  const rows = [...groups].sort((a, b) => bad(b[1]) - bad(a[1]) || natural.compare(clause(a[0]), clause(b[0])));
  const open = found.length <= MANY;
  $("list").replaceChildren(...rows.map(([r, cs]) => {
    const d = el("details", {}, el("summary", {}, el("span", { class: "name" }, el("b", {}, r.name), " ", el("small", {}, clause(r))), el("span", { class: "counts" }, ...marks(tally(cs)))));
    const put = () => { if (d.children.length === 1) d.append(el("p", { class: "asks" }, r.asks), rowsOf(cs)); };
    d.addEventListener("toggle", put, { once: true });
    if (open) { put(); d.open = true; }
    return d;
  }));
}
const rowsOf = (cs) => el("ul", { class: "rows" }, ...[...cs].sort((a, b) => ORDER.indexOf(a.result) - ORDER.indexOf(b.result))
  .map((c) => el("li", {}, el("span", {}, mark(c.result)), el("a", { href: page(c.id) }, title(c)))));

const get = async (f) => { const r = await fetch(f, { cache: "no-cache" }); if (!r.ok) throw new Error(`${f}: ${r.status}`); return r.json(); };

const show = () => list(state());
function go(s, replace) { history[replace ? "replaceState" : "pushState"](null, "", address(s)); }

try {
  // With no file of titles, the list has the titles of the suite.
  [data, titles] = await Promise.all([get("results.json"), get("titles.json").catch(() => ({}))]);
  if (data.format !== 2) throw new Error(`results.json has format ${data.format}`);
  const names = new Map(data.subjects.map((x) => [x.id, x.name]));
  for (const c of data.checks) {
    c.at = data.rules[c.rule];
    c.because = data.causes[c.cause];
    c.result = shown(c);
    c.text = `${title(c)} ${suite(c)} ${clause(c.at)} ${c.at.name} ${names.get(c.at.subject)} ${c.id}`.toLowerCase();
  }
  form = $("filters").elements;
  const old = state().check;
  if (data.checks.some((c) => c.id === old)) location.replace(page(old));
  else if (old) {
    $("error").textContent = "No check has this address. The check is not in this run, or it has a new name.";
    $("error").hidden = false;
  }
  const read = () => ({ q: form.q.value.trim(), subject: form.subject.value, spec: form.spec.value, rule: form.rule.value, cause: state().cause, result: $("results").querySelector(":checked")?.value || "" });
  let wait;
  form.q.addEventListener("input", () => { clearTimeout(wait); wait = setTimeout(() => { go(read(), true); show(); }, 120); });
  $("filters").addEventListener("change", (e) => {
    if (e.target === form.q) return;
    const s = read();
    // A clause that the new subject or specification does not have.
    const r = data.rules.find((x) => x.id === s.rule);
    if (r && e.target !== form.rule && (s.spec && r.spec !== s.spec || s.subject && r.subject !== s.subject)) s.rule = "";
    go(s);
    show();
  });
  $("filters").addEventListener("submit", (e) => e.preventDefault());
  document.addEventListener("click", (e) => {
    const a = e.target.closest("a");
    if (!a || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || a.pathname !== location.pathname || !a.closest("#main")) return;
    e.preventDefault();
    history.pushState(null, "", a.href);
    show();
    scrollTo(0, 0);
    form.q.focus({ preventScroll: true });
  });
  addEventListener("popstate", () => show());
  show();
} catch (e) {
  $("error").hidden = false;
  console.error(e);
}
