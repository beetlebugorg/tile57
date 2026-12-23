// Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
//
// The list of all checks, and the page of one check. The data is
// results.json (the format is at the top of tools/spec-page.tcl). The
// address has the state: ?q= &subject= &spec= &rule= &cause= &result= for
// the list, and ?check=ID for one check.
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
const day = (d) => new Date(`${d}T12:00:00Z`).toLocaleDateString("en-US", { dateStyle: "long", timeZone: "UTC" });
const RESULT = { fail: ["\u2717", "Fail"], purpose: ["\u2260", "Different on purpose"], untested: ["\u2013", "Not tested"], apart: ["\u25cb", "Not for a chart engine"], pass: ["\u2713", "Pass"] };
const ORDER = Object.keys(RESULT);
const WHY = {
  data: "The test data of this check was not on the computer of the run.",
  unwritten: "This check is a placeholder. It is not written yet.",
  level: "The test program cannot ask tile57 this question.",
  other: "The check did not run.",
};
const KIND = {
  fault: "This is a fault of tile57.",
  setup: "The fault is in the test program, and not in the chart.",
  open: "It is not decided if tile57 is wrong.",
};
// In the list: a failure that is no known fault of tile57.
const OTHER = { setup: "of the test program", open: "cause not decided" };
const mark = (r, n) => el("span", { class: `st ${r}` }, el("span", { "aria-hidden": "true" }, RESULT[r][0]), ` ${n === undefined ? RESULT[r][1] : `${num(n)} ${RESULT[r][1].toLowerCase()}`}`);
const title = (c) => c.rows ? `${c.title}, case ${c.row} of ${c.rows}` : c.title;
const tally = (list) => { const t = {}; for (const c of list) t[c.result] = (t[c.result] || 0) + 1; return t; };
const marks = (t) => ORDER.filter((r) => t[r]).flatMap((r) => [mark(r, t[r]), " "]);
const clause = (r) => `${r.spec} ${r.part}, ${r.clause}`;

let data, form;
const KEYS = ["q", "subject", "spec", "rule", "cause", "result"];
const state = () => { const p = new URLSearchParams(location.search); return Object.fromEntries([...KEYS, "check"].map((k) => [k, p.get(k) || ""])); };
const address = (s) => { const p = new URLSearchParams(); for (const [k, v] of Object.entries(s)) if (v) p.set(k, v); return p.size ? `checks.html?${p}` : "checks.html"; };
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
  $("one").hidden = true;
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
  const bad = (cs) => cs.reduce((n, c) => c.result !== "fail" ? n : n + (c.because?.safety ? 1e8 : c.because?.kind === "fault" ? 1e4 : 1), 0);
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
  .map((c) => el("li", {}, el("span", {}, mark(c.result), OTHER[c.because?.kind] ? el("small", {}, OTHER[c.because.kind]) : ""), link({ check: c.id }, title(c)))));

// The pictures load only for the page of a check.
let shots;
const get = async (f) => { const r = await fetch(f, { cache: "no-cache" }); if (!r.ok) throw new Error(`${f}: ${r.status}`); return r.json(); };
async function picture(c) {
  shots ||= Promise.all([get("failures.json"), get("successes.json")]);
  const [bad, good] = await shots;
  const figure = (cls, caption, src, alt, p) => {
    const box = el("div", { class: "pic" }, el("a", { href: src }, el("img", { src, alt, width: p.size[0], height: p.size[1], loading: "lazy" })));
    for (const [x, y, w] of p.rings) box.append(el("span", { class: "ring", style: `left:${x}%;top:${y}%;width:${w}%` }));
    return el("figure", { class: cls }, el("figcaption", {}, `${RESULT[cls][0]} ${caption}`), box);
  };
  const place = (p) => el("p", {}, `This is a real chart and not the test: NOAA ${p.cell}, 1:${num(p.scale)}, ${p.place}. ${p.setting} Not for navigation. `, el("a", { href: `pictures.html#${p.id}` }, "More about this picture"));
  if (c.because) {
    const p = bad.groups.flatMap((g) => g.causes).find((x) => x.id === c.because.id);
    return p && [el("h2", {}, "The same fault on a real chart"), el("p", {}, p.look), el("div", { class: "pair" }, figure("fail", "What tile57 draws now", p.before, p.alt_before, p), figure("pass", "What it must draw (with the fix)", p.after, p.alt_after, p)), place(p)];
  }
  if (c.result !== "pass") return null;
  const p = good.pictures.find((x) => x.rules.includes(`${c.at.spec} ${c.at.clause}`));
  return p && [el("h2", {}, "The same rule on a real chart"), el("p", {}, p.draws), el("div", { class: "pair" }, ...p.shots.map((x) => figure("pass", x.caption, x.src, x.alt, p))), place(p)];
}

function one(id, focus) {
  const c = data.checks.find((x) => x.id === id), box = $("one");
  $("browse").hidden = true;
  box.hidden = false;
  const back = () => link(from, "Back to the list", { class: "back" });
  const h1 = el("h1", { tabindex: "-1" }, c ? title(c) : "No check has this address");
  if (!c) { box.replaceChildren(back(), h1, el("p", {}, "The check is not in this run. It can have a new name.")); return; }
  document.title = `${title(c)} \u00b7 tile57`;
  const r = c.at, k = c.because, subject = data.subjects.find((x) => x.id === r.subject), run = data.runs.at(-1);
  const does = c.result === "pass" ? ["tile57 does what this check asks.", c.partly ? " The test program could not check each value, so this pass is weak." : ""]
    : c.result === "untested" ? [WHY[c.why]]
    : c.result === "apart" ? ["The check asks for a part of the display system of a ship, such as a route, the radar, or a button of the screen. No chart engine can run it."]
      : k ? [k.text, " ", k.kind === "purpose" ? k.risk : KIND[k.kind]] : ["The cause of this failure is not written yet."];
  const dl = el("dl", { class: "facts" });
  const fact = (name, ...v) => dl.append(el("dt", {}, name), el("dd", {}, ...v));
  fact("What the rule asks", r.asks);
  fact("What tile57 does", ...does);
  if (k?.kind === "fault" && k.risk) fact("Why it matters", k.risk);
  fact("Clause", link({ rule: r.id }, clause(r)), `: ${r.name}`);
  fact("Subject", link({ subject: r.subject }, subject.name));
  if (k) { const n = data.checks.filter((x) => x.because === k).length; if (n > 1) fact("Same cause", link({ cause: k.id }, many(n, "check"))); }
  fact("Looks at", c.level === "pixels" ? "The finished picture" : c.level === "data" ? "The data that tile57 keeps" : "The symbols, lines, colors, and texts that tile57 selects");
  const past = c.history || [[0, c.result]];
  fact("History", el("ul", { class: "past" }, ...past.map(([i, res]) => el("li", {}, mark(res), ` since the run of ${day(data.runs[i].date)}, commit ${data.runs[i].tile57.commit.slice(0, 10)}`))));
  fact("Run", `${day(run.date)}, tile57 `, el("a", { href: `https://github.com/beetlebugorg/tile57/commit/${run.tile57.commit}` }, el("code", {}, run.tile57.commit.slice(0, 10))), ", test suite ", el("code", {}, run.suite.commit.slice(0, 10)));
  fact("ID", el("code", {}, c.id), ". The suite is private. A person who has it finds the test with ", el("code", {}, `tclsh tools/spec-page.tcl find ${c.id} REPORT`), ".");
  const see = el("div", { class: "see" }), same = data.checks.filter((x) => x.at === r && x !== c);
  box.replaceChildren(back(), el("p", { class: "verdict" }, mark(c.result)), h1, dl, see,
    ...(same.length ? [el("h2", {}, "Other checks of this rule"), rowsOf(same.slice(0, 12)), same.length > 12 ? el("p", {}, link({ rule: r.id }, `All ${many(same.length + 1, "check")} of this rule`)) : ""] : []));
  picture(c).then((kids) => { if (kids) see.append(...kids); }).catch((e) => console.error(e));
  if (focus) { scrollTo(0, 0); h1.focus({ preventScroll: true }); }
}

let from = {}; // the list that the reader comes from
function show(focus) {
  const s = state();
  if (s.check) return one(s.check, focus);
  from = s;
  list(s);
}
function go(s, replace) { history[replace ? "replaceState" : "pushState"](null, "", address(s)); }

try {
  data = await get("results.json");
  if (data.format !== 2) throw new Error(`results.json has format ${data.format}`);
  const names = new Map(data.subjects.map((x) => [x.id, x.name]));
  for (const c of data.checks) {
    c.at = data.rules[c.rule];
    c.because = data.causes[c.cause];
    c.text = `${title(c)} ${clause(c.at)} ${c.at.name} ${names.get(c.at.subject)} ${c.id}`.toLowerCase();
  }
  form = $("filters").elements;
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
    show(true);
    if (!state().check) { scrollTo(0, 0); form.q.focus({ preventScroll: true }); }
  });
  addEventListener("popstate", () => show());
  show();
} catch (e) {
  $("error").hidden = false;
  console.error(e);
}
