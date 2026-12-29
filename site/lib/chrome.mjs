import { wolf } from './art.mjs';
import { escapeHtml } from './markdown.mjs';
import { capabilitiesPath } from '../capabilities.mjs';
import { features } from '../features.mjs';

function brand(base) {
  return `<a class="brand" href="${base}/" aria-label="Wolfmux home">
    <svg viewBox="0 0 127 81" aria-hidden="true">${wolf}</svg>Wolfmux</a>`;
}

const arrow = '<span aria-hidden="true">↗</span>';

export function header({ site: { base, repoUrl }, version }) {
  const product = features.map ? '#product' : features.macApp ? '#mac' : '';
  return `<a class="skip-link" href="#main">Skip to content</a>
<header class="masthead">
  ${brand(base)}
  <nav aria-label="Main">
    <a href="${base}/${product}">Product</a>
    <a href="${base}${capabilitiesPath}">Capabilities</a>
    <a href="${base}/#teamwork">Teamwork</a>
    <a href="${base}/docs/">Docs ${arrow}</a>
  </nav>
  <div class="repository">
    <a href="${repoUrl}/releases" class="statusline__version">v${escapeHtml(version)}</a>
    <a href="${repoUrl}">GitHub ${arrow}</a>
  </div>
</header>`;
}

export function footer({ base, repoUrl }) {
  return `<footer class="site-footer">
  ${brand(base)}
  <nav aria-label="Footer">
    <a href="${base}${capabilitiesPath}">Capabilities</a>
    <a href="${base}/wiki/">Wiki</a>
    <a href="${base}/docs/">Docs ${arrow}</a>
    <a href="${repoUrl}">GitHub ${arrow}</a>
  </nav>
</footer>`;
}
