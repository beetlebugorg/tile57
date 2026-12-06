// The header of this site: its place in the kit menu, its glyph and name,
// its links (at most five; bb-keep stays on a phone), and the close sites.
// "active" is a pattern of the path that marks a link as the current one.
export default {
  here: 'https://beetlebug.org/tile57/',
  glyph: '57',
  name: 'tile57',
  links: [
    {to: '/demo', label: 'Demo', keep: true, active: '^/tile57/demo'},
    {to: '/contributing', label: 'Contributing', active: '^/tile57/contributing'},
    {href: 'https://github.com/beetlebugorg/tile57', label: 'GitHub'},
  ],
  sibs: [
    {href: 'https://beetlebug.org/chartplotter/', label: 'chartplotter'},
    {href: 'https://beetlebug.org/tile57-opencpn-plugin/', label: 'tile57 for OpenCPN'},
  ],
};
