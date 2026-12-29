// The agreement of NOAA for the sample charts. NOAA gives its charts away with
// a user agreement, and whoever passes them on shows it. The sample comes from
// this site, so the page asks before it loads one byte of it, once on each
// device. The full text comes with the charts, as USERAGREEMENT.TXT of their
// package, and it stands in the box: NOAA asks that the agreement itself is
// displayed. With no text the page offers no sample. A person who drops in charts got them from NOAA, and is not asked.

export const NOAA_AGREEMENT_URL = "https://www.charts.noaa.gov/ENCs/ENC_Agreement.shtml";
export const NOAA_CHARTS_URL = "https://charts.noaa.gov/ENCs/ENCs.shtml";
const KEY = "tile57-noaa-agreement";

// A browser can refuse its storage: then the page asks at each visit.
export const hasAgreed = (storage) => { try { return storage().getItem(KEY) === "1"; } catch { return false; } };
const keep = (storage) => { try { storage().setItem(KEY, "1"); } catch { /* asked again next time */ } };

export const AGREEMENT_STYLE = `
  #agreement { box-sizing:border-box; width:min(460px, calc(100vw - 32px)); max-height:calc(100dvh - 32px); padding:0;
    border:0; border-radius:16px; overflow:auto; overscroll-behavior:contain;
    background:var(--ui-surface); color:var(--ui-text);
    box-shadow:0 12px 44px rgba(0,0,0,.35); font:16px/1.45 system-ui,sans-serif; }
  #agreement::backdrop { background:rgba(10,18,26,.5); }
  #agreement .in { padding:24px 24px 0; }
  #agreement h2 { margin:0 0 6px; font-size:21px; line-height:1.25; }
  #agreement h2:focus { outline:none; }
  #agreement h3 { margin:10px 0 8px; padding-top:16px; border-top:1px solid var(--ui-border-2); font-size:17px; }
  #agreement-text { padding-bottom:20px; font-size:15px; white-space:pre-wrap; overflow-wrap:anywhere; }
  #agreement p { margin:0; }
  #agreement dl { margin:12px 0 0; }
  #agreement dt { font-weight:650; }
  #agreement dd { margin:0 0 12px; }
  #agreement .ours { margin:12px 0 16px; padding:12px 14px; border-radius:10px; background:var(--ui-surface-2); }
  #agreement .links { display:flex; flex-wrap:wrap; gap:0 22px; margin-top:6px; }
  #agreement .links a { color:var(--ui-accent); line-height:44px; }
  #agreement .ends { position:sticky; bottom:0; display:flex; gap:10px; padding:12px 24px calc(20px + env(safe-area-inset-bottom,0px));
    background:var(--ui-surface); border-top:1px solid var(--ui-border-2); }
  #agreement .ends button { flex:1; min-height:48px; border-radius:10px; font:600 16px system-ui,sans-serif; cursor:pointer;
    border:1px solid var(--ui-border-strong); background:none; color:var(--ui-text); }
  #agreement .ends .yes { background:var(--ui-accent); border-color:var(--ui-accent); color:var(--ui-accent-text); }
  #agreement :is(a, button):focus-visible { outline:3px solid var(--ui-accent); outline-offset:2px; }
  @media (max-width:600px) {
    #agreement { width:100%; max-width:none; margin:auto 0 0; max-height:calc(100dvh - 20px); border-radius:18px 18px 0 0; }
    #agreement .in { padding:22px 20px 0; } #agreement .ends { padding-left:20px; padding-right:20px; } }
  /* A phone on its side: the text gets each line that it can. */
  @media (max-height:500px) {
    #agreement { width:min(620px, 100vw - 24px); max-height:calc(100dvh - 12px); margin:auto auto 0; border-radius:16px 16px 0 0; }
    #agreement .in { padding-top:14px; }
    #agreement .ends { padding-top:8px; padding-bottom:calc(8px + env(safe-area-inset-bottom,0px)); }
    #agreement .ends button { min-height:44px; } }
`;

export const AGREEMENT_CHROME = `
  <dialog id="agreement" aria-labelledby="agreement-title">
    <div class="in">
      <h2 id="agreement-title" tabindex="-1" autofocus>Before you open these charts</h2>
      <p class="ours"><b>These copies come from us, and not from NOAA.</b> So they are not official, and they do not meet the rules for ships that must carry charts. <span id="agreement-day"></span></p>
      <p>The charts are free. This is what NOAA asks and warns of, in short:</p>
      <dl>
        <dt>Keep them new</dt><dd>NOAA has new editions each week. You are the one who must have the newest.</dd>
        <dt>Many depths are old</dt><dd>Much of the depth information comes from surveys made before 1940.</dd>
        <dt>The full text counts</dt><dd>You find it below, as NOAA wrote it.</dd>
      </dl>
      <div class="links"><a href="${NOAA_AGREEMENT_URL}" target="_blank" rel="noopener">The agreement at NOAA</a><a href="${NOAA_CHARTS_URL}" target="_blank" rel="noopener">Charts from NOAA itself</a></div>
      <h3>The full agreement</h3>
      <div id="agreement-text"></div>
    </div>
    <div class="ends"><button type="button" class="no">No, go back</button><button type="button" class="yes">I agree</button></div>
  </dialog>
`;

// 2026-12-28 as "28 December 2026". What is no such day stays as it is.
const dayWords = (day) => { const d = /^\d{4}-\d\d-\d\d$/.test(day) ? new Date(`${day}T00:00:00Z`) : NaN; return isNaN(d) ? day : d.toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" }); };

// The text of the agreement for a page, or "" when TEXT is something else, such
// as the start page that some servers send for a missing file.
export const agreementText = (text) =>
  /^\s*USER AGREEMENT/i.test(text) ? text.replace(/[ \t\r]+$/gm, "").replace(/^\s*USER AGREEMENT\s*/i, "").replace(/\n{3,}/g, "\n\n").trim() : "";

// Resolves to true when the person agrees now, or did so before on this device.
// DAY is the day on which this site got the charts. Esc and the back gesture are a no.
export function askAgreement(root, text, day, storage = () => localStorage) {
  if (hasAgreed(storage)) return Promise.resolve(true);
  const box = root.querySelector("#agreement");
  root.querySelector("#agreement-day").textContent = day ? `We got them on ${dayWords(day)}.` : "";
  root.querySelector("#agreement-text").textContent = text;
  return new Promise((resolve) => {
    let yes = false;
    box.querySelector(".yes").onclick = () => { yes = true; box.close(); };
    box.querySelector(".no").onclick = () => box.close();
    box.addEventListener("close", () => { if (yes) keep(storage); resolve(yes); }, { once: true });
    box.showModal();
    box.scrollTop = 0;
  });
}
