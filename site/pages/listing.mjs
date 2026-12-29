// The /wiki/ and /docs/ index pages, and the 404 page.
import { escapeHtml } from '../lib/markdown.mjs';

function pageList(site, pages) {
  const items = pages
    .map(
      (page) => `<li>
  <a href="${site.base}${page.url}">${escapeHtml(page.title)}</a>
  <p>${escapeHtml(page.description)}</p>
</li>`,
    )
    .join('\n');
  return `<ul class="page-list">\n${items}\n</ul>`;
}

export function renderIndexBody({ site, title, intro, groups = [], crumbs, html, content, mainClass = 'listing' }) {
  const trail = crumbs
    .map((crumb, index) =>
      index === crumbs.length - 1
        ? `<li aria-current="page">${escapeHtml(crumb.title)}</li>`
        : `<li><a href="${site.base}${crumb.url}">${escapeHtml(crumb.title)}</a></li>`,
    )
    .join('');
  const sections = groups
    .map((group) => `${group.heading ? `<h2>${escapeHtml(group.heading)}</h2>` : ''}\n${pageList(site, group.pages)}`)
    .join('\n');
  return `<main id="main" class="${escapeHtml(mainClass)}">
  <nav class="breadcrumbs" aria-label="Breadcrumb"><ol>${trail}</ol></nav>
  <header class="doc__header">
    <h1>${escapeHtml(title)}</h1>
    ${intro ? `<p class="doc__lede">${escapeHtml(intro)}</p>` : ''}
  </header>
  ${content ?? (html ? `<article class="prose">${html}</article>` : sections)}
</main>`;
}

export function renderNotFoundBody({ site }) {
  return `<main id="main" class="listing">
  <header class="doc__header">
    <h1>Page not found</h1>
    <p class="doc__lede">Nothing lives at this address. It may have moved when the docs were reorganised.</p>
  </header>
  <ul class="page-list">
    <li><a href="${site.base}/">Home</a><p>What Wolfmux is and what it does.</p></li>
    <li><a href="${site.base}/wiki/">Wiki</a><p>Guides, from installation to troubleshooting.</p></li>
    <li><a href="${site.base}/docs/">Reference</a><p>The repository's full documentation.</p></li>
  </ul>
</main>`;
}
