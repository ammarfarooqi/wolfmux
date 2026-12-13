// The HTML shell shared by every page: head tags, the status-line header,
// the footer, and the three-column layout of a wiki or reference page.
import { escapeHtml } from './markdown.mjs';
import { POSITIONING, CREATOR } from '../positioning.mjs';

const TOC_MIN_HEADINGS = 3;
const CSP = [
  "default-src 'self'",
  "img-src 'self' data:",
  "style-src 'self'",
  "script-src 'self'",
  "font-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'none'",
].join('; ');

const jsonLdTag = (data) =>
  `<script type="application/ld+json">${JSON.stringify(data).replace(/</g, '\\u003c')}</script>`;

function head({ site, page, assetVersion }) {
  const { origin, base } = site;
  const canonical = `${origin}${base}${page.url}`;
  const image = `${origin}${base}${site.socialImage}`;
  const fullTitle = page.url === '/' ? site.homeTitle : `${page.metaTitle ?? page.title} | ${site.name}`;
  const robots = page.noindex ? 'noindex' : 'index, follow, max-image-preview:large';
  return `<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="${CSP}">
<title>${escapeHtml(fullTitle)}</title>
<meta name="description" content="${escapeHtml(page.description)}">
<meta name="robots" content="${robots}">
<link rel="canonical" href="${canonical}">
<meta name="theme-color" content="#0b1020">
<meta name="color-scheme" content="dark">
<meta property="og:type" content="${page.url === '/' ? 'website' : 'article'}">
<meta property="og:site_name" content="${site.name}">
<meta property="og:title" content="${escapeHtml(fullTitle)}">
<meta property="og:description" content="${escapeHtml(page.description)}">
<meta property="og:url" content="${canonical}">
<meta property="og:image" content="${image}">
<meta property="og:image:width" content="1280">
<meta property="og:image:height" content="640">
<meta property="og:image:alt" content="${escapeHtml(site.socialImageAlt)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${escapeHtml(fullTitle)}">
<meta name="twitter:description" content="${escapeHtml(page.description)}">
<meta name="twitter:image" content="${image}">
<meta name="twitter:image:alt" content="${escapeHtml(site.socialImageAlt)}">
<link rel="icon" href="${base}/assets/img/wolf.svg" type="image/svg+xml">
<link rel="sitemap" type="application/xml" href="${base}/sitemap.xml">
<link rel="preload" href="${base}/assets/fonts/ibm-plex-sans-latin-wght-normal.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="${base}/assets/site.css?v=${assetVersion}">
<script src="${base}/assets/site.js?v=${assetVersion}" defer></script>
${(page.jsonLd ?? []).map(jsonLdTag).join('\n')}
</head>`;
}

function header({ site, page, version }) {
  const { base } = site;
  const items = [
    { href: '/#capabilities', label: 'Capabilities', section: 'home' },
    { href: '/wiki/quick-start/', label: 'Quick start', section: 'quick-start' },
    { href: '/wiki/', label: 'Wiki', section: 'wiki' },
    { href: '/docs/', label: 'Reference', section: 'docs' },
  ];
  const links = items
    .map(({ href, label, section }) => {
      const current = page.section === section ? ' aria-current="true"' : '';
      return `<li><a href="${base}${href}"${current}>${label}</a></li>`;
    })
    .join('');
  return `<a class="skip-link" href="#main">Skip to content</a>
<header class="statusline">
  <a class="statusline__brand" href="${base}/" aria-label="Wolfmux home">
    <img src="${base}/assets/img/wolf.svg" width="30" height="27" alt="">
    <span>wolfmux</span>
  </a>
  <nav class="statusline__nav" aria-label="Main navigation"><ul>${links}</ul></nav>
  <a class="statusline__repo" href="${site.repoUrl}" rel="noopener">GitHub <span class="statusline__version">v${escapeHtml(version)}</span></a>
</header>`;
}

function footer({ site, nav }) {
  const { base } = site;
  const list = (pages) =>
    pages.map((p) => `<li><a href="${base}${p.url}">${escapeHtml(p.navTitle ?? p.title)}</a></li>`).join('');
  return `<footer class="site-footer">
  <div class="site-footer__grid">
    <div class="site-footer__about">
      <p class="site-footer__name">wolfmux</p>
      <p>${escapeHtml(POSITIONING.footer)}</p>
      <p class="site-footer__creator">${escapeHtml(CREATOR.line)} <a href="${CREATOR.url}" rel="author noopener">${escapeHtml(CREATOR.name)}</a></p>
      <ul class="site-footer__links">
        <li><a href="${site.repoUrl}" rel="noopener">Source on GitHub</a></li>
        <li><a href="${site.repoUrl}/releases" rel="noopener">Releases</a></li>
        <li><a href="${site.repoUrl}/issues" rel="noopener">Issues</a></li>
      </ul>
    </div>
    <nav aria-label="Wiki pages"><h2>Wiki</h2><ul>${list(nav.wiki)}</ul></nav>
    <nav aria-label="Reference pages"><h2>Reference</h2><ul>${list(nav.docs)}</ul></nav>
  </div>
</footer>`;
}

export function renderShell({ site, page, version, assetVersion, nav, body }) {
  return `<!doctype html>
<html lang="en">
${head({ site, page, assetVersion })}
<body class="page-${page.kind}">
${header({ site, page, version })}
${body}
${footer({ site, nav })}
</body>
</html>
`;
}

function breadcrumbs(site, crumbs) {
  const items = crumbs
    .map((crumb, index) =>
      index === crumbs.length - 1
        ? `<li aria-current="page">${escapeHtml(crumb.title)}</li>`
        : `<li><a href="${site.base}${crumb.url}">${escapeHtml(crumb.title)}</a></li>`,
    )
    .join('');
  return `<nav class="breadcrumbs" aria-label="Breadcrumb"><ol>${items}</ol></nav>`;
}

function sideNav(site, nav, currentUrl) {
  const list = (pages) =>
    pages
      .map((p) => {
        const current = p.url === currentUrl ? ' aria-current="page"' : '';
        return `<li><a href="${site.base}${p.url}"${current}>${escapeHtml(p.navTitle ?? p.title)}</a></li>`;
      })
      .join('');
  return `<aside class="doc-nav">
  <nav aria-label="Wiki"><h2><a href="${site.base}/wiki/">Wiki</a></h2><ul>${list(nav.wiki)}</ul></nav>
  <nav aria-label="Reference"><h2><a href="${site.base}/docs/">Reference</a></h2><ul>${list(nav.docs)}</ul></nav>
</aside>`;
}

function tableOfContents(headings) {
  const sections = headings.filter((heading) => heading.depth === 2);
  if (sections.length < TOC_MIN_HEADINGS) return '';
  const items = sections.map((h) => `<li><a href="#${h.id}">${escapeHtml(h.text)}</a></li>`).join('');
  return `<aside class="doc-toc"><nav aria-label="On this page"><h2>On this page</h2><ul>${items}</ul></nav></aside>`;
}

function pager(site, { prev, next }) {
  if (!prev && !next) return '';
  const link = (target, rel, label) =>
    target
      ? `<a class="pager__link pager__link--${rel}" rel="${rel}" href="${site.base}${target.url}"><span>${label}</span>${escapeHtml(target.navTitle ?? target.title)}</a>`
      : '<span></span>';
  return `<nav class="pager" aria-label="Previous and next page">${link(prev, 'prev', 'Previous')}${link(next, 'next', 'Next')}</nav>`;
}

/** The body of a wiki or reference page. `page.html` is already-rendered content. */
export function renderDocBody({ site, page, nav }) {
  const sourceUrl = `${site.repoUrl}/blob/${site.branch}/${page.source}`;
  const sourceLink = page.source
    ? `<p class="doc__source"><a href="${sourceUrl}" rel="noopener">View this page's source on GitHub</a></p>`
    : '';
  return `<div class="doc-shell">
<main id="main" class="doc">
  ${breadcrumbs(site, page.crumbs)}
  <article>
    <header class="doc__header">
      <h1>${escapeHtml(page.title)}</h1>
      ${page.showDescription ? `<p class="doc__lede">${escapeHtml(page.description)}</p>` : ''}
    </header>
    <div class="prose">
${page.html}
    </div>
    ${pager(site, page)}
    ${sourceLink}
  </article>
</main>
${sideNav(site, nav, page.url)}
${tableOfContents(page.headings ?? [])}
</div>`;
}
