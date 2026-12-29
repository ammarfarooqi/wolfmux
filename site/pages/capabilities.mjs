import { capabilitiesDescription, capabilitiesPath, capabilityGroups, featuredCapabilities } from '../capabilities.mjs';
import { escapeHtml, renderInlineText } from '../lib/markdown.mjs';
import { breadcrumbJsonLd } from '../lib/seo.mjs';
import { renderIndexBody } from './listing.mjs';

function capabilityItem(base, { id, name, claim, docs }) {
  return `<li id="${id}">
    <h3><a href="${base}${escapeHtml(docs)}">${renderInlineText(name)}</a></h3>
    <p>${renderInlineText(claim)}</p>
  </li>`;
}

export function capabilitiesPage(site) {
  const title = 'Capabilities';
  const description = capabilitiesDescription;
  const crumbs = [{ title: site.name, url: '/' }, { title, url: capabilitiesPath }];
  const jumpLinks = capabilityGroups.map(({ id, title }) => `<li><a href="#${id}">${escapeHtml(title)}</a></li>`);
  const groups = capabilityGroups.map(({ id, title, intro, items, highlightCount, note }) => {
    const highlights = items.slice(0, highlightCount).map((item) => capabilityItem(site.base, item)).join('');
    const remaining = items.slice(highlightCount).map((item) => capabilityItem(site.base, item)).join('');
    return `<section id="${id}" class="capability-group" aria-labelledby="${id}-title">
    <div class="capability-group__heading">
      <h2 id="${id}-title">${escapeHtml(title)}</h2>
      ${intro ? `<p>${renderInlineText(intro)}</p>` : ''}
    </div>
    <div>
      <ul class="capability-rows capability-highlights" role="list">${highlights}</ul>
      ${remaining ? `<ul class="capability-rows capability-details" role="list">${remaining}</ul>` : ''}
      ${note ? `<p class="capability-note">${renderInlineText(note)}</p>` : ''}
    </div>
  </section>`;
  });
  const content = `<nav class="capability-jump" aria-label="Capability groups">
    <ul role="list">${jumpLinks.join('')}</ul>
  </nav>
  <div class="capability-groups">${groups.join('')}</div>`;
  return {
    kind: 'index',
    section: 'capabilities',
    source: 'site/capabilities.mjs',
    url: capabilitiesPath,
    title,
    description,
    links: capabilityGroups.flatMap(({ items }) => items.map(({ docs }) => `${site.base}${docs}`)),
    jsonLd: [breadcrumbJsonLd(site, crumbs)],
    body: renderIndexBody({ site, title, intro: description, crumbs, content, mainClass: 'capability-catalog' }),
  };
}

export function renderHomeCapabilities(base) {
  const cards = featuredCapabilities.map(({ id, name, claim }) => `<li>
      <h3><a href="${base}${capabilitiesPath}#${id}">${renderInlineText(name)}</a></h3>
      <p>${renderInlineText(claim)}</p>
    </li>`);
  return `<section id="capabilities" class="home-capabilities" aria-labelledby="home-capabilities-title">
    <div class="home-capabilities__heading">
      <h2 id="home-capabilities-title">Capabilities</h2>
      <a href="${base}${capabilitiesPath}">All capabilities <span aria-hidden="true">→</span></a>
    </div>
    <ul class="capability-cards" role="list">${cards.join('')}</ul>
  </section>`;
}
