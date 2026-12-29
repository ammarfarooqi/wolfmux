// Structured data, the sitemap and robots.txt.
import { plainText } from './markdown.mjs';
import { CREATOR } from '../positioning.mjs';

const authorJsonLd = { '@type': 'Person', name: CREATOR.name, url: CREATOR.url };

const absolute = (site, url) => `${site.origin}${site.base}${url}`;

export function softwareJsonLd(site, version) {
  const app = {
    '@type': 'SoftwareApplication',
    name: site.name,
    description: site.description,
    url: absolute(site, '/'),
    applicationCategory: 'DeveloperApplication',
    operatingSystem: 'macOS',
    softwareVersion: version,
    sameAs: site.repoUrl,
    downloadUrl: site.repoUrl,
    image: absolute(site, site.socialImage),
    author: authorJsonLd,
    softwareRequirements: 'macOS, tmux, git, jq, sqlite3 3.38 or newer, and Claude Code signed in',
    license: `${site.repoUrl}/blob/${site.branch}/LICENSE`,
  };
  const source = {
    '@type': 'SoftwareSourceCode',
    name: `${site.name} source code`,
    codeRepository: site.repoUrl,
    programmingLanguage: 'Shell',
    license: app.license,
    author: app.author,
  };
  return { '@context': 'https://schema.org', '@graph': [app, source] };
}

export function websiteJsonLd(site) {
  return {
    '@context': 'https://schema.org',
    '@type': 'WebSite',
    name: site.name,
    url: absolute(site, '/'),
    description: site.description,
    author: authorJsonLd,
  };
}

export function breadcrumbJsonLd(site, crumbs) {
  return {
    '@context': 'https://schema.org',
    '@type': 'BreadcrumbList',
    itemListElement: crumbs.map((crumb, index) => ({
      '@type': 'ListItem',
      position: index + 1,
      name: crumb.title,
      item: absolute(site, crumb.url),
    })),
  };
}

export function articleJsonLd(site, page) {
  return {
    '@context': 'https://schema.org',
    '@type': 'TechArticle',
    headline: page.title,
    description: page.description,
    url: absolute(site, page.url),
    image: absolute(site, site.socialImage),
    ...(page.modified ? { dateModified: page.modified } : {}),
    author: { '@type': 'Organization', name: site.name, url: site.repoUrl },
    isPartOf: { '@type': 'WebSite', name: site.name, url: absolute(site, '/') },
  };
}

/** Every `### question` and the text under it, up to the next heading. */
export function extractFaq(markdown) {
  const entries = [];
  const pattern = /^### +(.+)\n([\s\S]*?)(?=^#{2,3} |(?![\s\S]))/gm;
  for (const match of markdown.matchAll(pattern)) {
    const answer = plainText(match[2]);
    if (answer) entries.push({ question: plainText(match[1]), answer });
  }
  return entries;
}

export function faqJsonLd(entries) {
  return {
    '@context': 'https://schema.org',
    '@type': 'FAQPage',
    mainEntity: entries.map(({ question, answer }) => ({
      '@type': 'Question',
      name: question,
      acceptedAnswer: { '@type': 'Answer', text: answer },
    })),
  };
}

export function sitemapXml(site, pages) {
  const entries = pages.map((page) => {
    const lastmod = page.modified ? `<lastmod>${page.modified.slice(0, 10)}</lastmod>` : '';
    return `  <url><loc>${absolute(site, page.url)}</loc>${lastmod}</url>`;
  });
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    ...entries,
    '</urlset>',
    '',
  ].join('\n');
}

export function robotsTxt(site) {
  return `User-agent: *\nAllow: /\n\nSitemap: ${absolute(site, '/sitemap.xml')}\n`;
}
