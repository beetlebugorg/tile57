// The theme button of the beetlebug kit, for Docusaurus.
//
// The kit keeps the choice (Auto, Light, or Dark) in localStorage under
// "beetlebug-theme", and bb.js reads an absent data-theme as Auto.
// Docusaurus always sets data-theme to the color in effect, and keeps the
// choice in "theme". So this module takes each click of the button before
// bb.js: it saves the choice under both keys, sets data-theme and
// data-theme-choice the way Docusaurus does, labels the button, and sends
// "themechange". The Navbar passes the choice on to Docusaurus, and
// renders the label too, so a render of React keeps it. An inline
// script in the head (docusaurus.config.js) copies the choice of the kit
// to "theme" before the first paint, for a choice made on another site.
const KEY = 'beetlebug-theme';
const NEXT = {auto: 'light', light: 'dark', dark: 'auto'};
const NAME = {auto: 'Auto', light: 'Light', dark: 'Dark'};
const ICON = {auto: '◐', light: '○', dark: '●'};

export function choice() {
  try {
    const t = localStorage.getItem(KEY);
    return t === 'light' || t === 'dark' ? t : 'auto';
  } catch {
    return 'auto';
  }
}

// The inside, the aria-label, and the title of the button, as bb.js has them.
export function buttonOf(t) {
  return {
    html: `<span class="tt-icon" aria-hidden="true">${ICON[t]}</span><span class="tt-text">${NAME[t]}</span>`,
    label: `Color theme: ${NAME[t]}. Change to ${NAME[NEXT[t]]}`,
    title: `Color theme: ${NAME[t]}`,
  };
}

function label() {
  const b = buttonOf(choice());
  for (const el of document.querySelectorAll('.bb-theme')) {
    el.innerHTML = b.html;
    el.setAttribute('aria-label', b.label);
    el.title = b.title;
  }
}

function set(t) {
  try {
    if (t === 'auto') {
      localStorage.removeItem(KEY);
      localStorage.removeItem('theme');
    } else {
      localStorage.setItem(KEY, t);
      localStorage.setItem('theme', t);
    }
  } catch { /* no storage: the choice applies to this page only */ }
  const dark = matchMedia('(prefers-color-scheme: dark)').matches;
  const root = document.documentElement;
  root.dataset.theme = t === 'auto' ? (dark ? 'dark' : 'light') : t;
  root.dataset.themeChoice = t === 'auto' ? 'system' : t;
  label();
  document.dispatchEvent(new CustomEvent('themechange', {detail: t, bubbles: true}));
}

if (typeof document !== 'undefined') {
  // The capture phase runs before the listener of bb.js on the button.
  document.addEventListener('click', (e) => {
    const b = e.target.closest && e.target.closest('.bb-theme');
    if (!b) return;
    e.stopPropagation();
    const open = document.querySelector('details.bb-switch[open]');
    if (open) open.removeAttribute('open');
    set(NEXT[choice()]);
  }, true);
  // bb.js labels the button from data-theme, which is never absent here.
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', label);
  else label();
}

// A page of another kind mounts a new header.
export function onRouteDidUpdate() {
  label();
}
