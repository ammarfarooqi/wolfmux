import { capabilitiesPath, capabilityGroups, featuredCapabilities } from '../capabilities.mjs';
import { escapeHtml } from '../lib/markdown.mjs';
import { breadcrumbJsonLd } from '../lib/seo.mjs';
import { renderIndexBody } from './listing.mjs';

function codeWords(text) {
  const words = text.split(' ').map((word) => `<span class="command-word">${escapeHtml(word)}</span>`);
  return `<code>${words.join(' ')}</code>`;
}

const inlineText = (text) => text.split('`').map((part, index) =>
  index % 2 ? codeWords(part) : escapeHtml(part)).join('');

function capabilityItem(base, { id, name, claim, docs }) {
  return `<li id="${id}">
    <h3><a href="${base}${escapeHtml(docs)}">${inlineText(name)}</a></h3>
    <p>${inlineText(claim)}</p>
  </li>`;
}

export function capabilitiesPage(site) {
  const title = 'Capabilities';
  const description = 'Explore how Wolfmux runs AI engineering teams, keeps work isolated, mixes models, shows progress, and recovers interrupted work.';
  const crumbs = [{ title: site.name, url: '/' }, { title, url: capabilitiesPath }];
  const jumpLinks = capabilityGroups.map(({ id, title }) => `<li><a href="#${id}">${escapeHtml(title)}</a></li>`);
  const groups = capabilityGroups.map(({ id, title, intro, items, highlightCount, note }) => {
    const highlights = items.slice(0, highlightCount).map((item) => capabilityItem(site.base, item)).join('');
    const remaining = items.slice(highlightCount).map((item) => capabilityItem(site.base, item)).join('');
    return `<section id="${id}" class="capability-group" aria-labelledby="${id}-title">
    <div class="capability-group__heading">
      <h2 id="${id}-title">${escapeHtml(title)}</h2>
      ${intro ? `<p>${inlineText(intro)}</p>` : ''}
    </div>
    <div>
      <ul class="capability-rows capability-highlights" role="list">${highlights}</ul>
      ${remaining ? `<ul class="capability-rows capability-details" role="list">${remaining}</ul>` : ''}
      ${note ? `<p class="capability-note">${inlineText(note)}</p>` : ''}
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
      <h3><a href="${base}${capabilitiesPath}#${id}">${inlineText(name)}</a></h3>
      <p>${inlineText(claim)}</p>
    </li>`);
  return `<section id="capabilities" class="home-capabilities" aria-labelledby="home-capabilities-title">
    <div class="home-capabilities__heading">
      <h2 id="home-capabilities-title">Capabilities</h2>
      <a href="${base}${capabilitiesPath}">All capabilities <span aria-hidden="true">→</span></a>
    </div>
    <ul class="capability-cards" role="list">${cards.join('')}</ul>
  </section>`;
}
