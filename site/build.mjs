// Builds the Wolfmux site into site/dist: the home page, the wiki written in
// site/wiki, and the repository's own docs rendered under /docs/.
// Run: npm run build   (from site/)
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { ADR_DIR, ADR_SKIP, ASSET_DIRS, REFERENCE_DOCS, SITE } from './config.mjs';
import { renderDocBody, renderShell } from './lib/layout.mjs';
import { createLinkResolver, parseFrontMatter, renderMarkdown, truncate } from './lib/markdown.mjs';
import {
  articleJsonLd,
  breadcrumbJsonLd,
  extractFaq,
  faqJsonLd,
  robotsTxt,
  sitemapXml,
  softwareJsonLd,
  websiteJsonLd,
} from './lib/seo.mjs';
import { features } from './features.mjs';
import { screenshots, screenshotSizes } from './lib/screenshots.mjs';
import { capabilitiesPage } from './pages/capabilities.mjs';
import { renderHome } from './pages/home.mjs';
import { renderIndexBody, renderNotFoundBody } from './pages/listing.mjs';

const SITE_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_DIR = path.resolve(SITE_DIR, '..');
const RELEASE_DOCS_DIR = process.env.WOLFMUX_RELEASE_DOCS_DIR;
const REPO_DOCS_DIR = RELEASE_DOCS_DIR || REPO_DIR;
const DIST_DIR = path.join(SITE_DIR, 'dist');
const WIKI_DIR = path.join(SITE_DIR, 'wiki');
const CSS_FILES = ['tokens.css', 'base.css', 'chrome.css', 'home.css', 'docs.css', 'capabilities.css'];
const FONT_FILES = [
  '@fontsource-variable/manrope/files/manrope-latin-wght-normal.woff2',
  '@fontsource/barlow-condensed/files/barlow-condensed-latin-800-normal.woff2',
];
const FONT_LICENSES = {
  '@fontsource-variable/manrope': 'Manrope-OFL.txt',
  '@fontsource/barlow-condensed': 'Barlow-Condensed-OFL.txt',
};
const META_TITLE_MAX = 58;
const DESCRIPTION_MIN = 80;
const HOME_CRUMB = { title: 'Wolfmux', url: '/' };

const readRepo = (repoPath) => fs.readFileSync(path.join(REPO_DOCS_DIR, repoPath), 'utf8');

function writeDist(relativePath, content) {
  const target = path.join(DIST_DIR, relativePath);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, content);
}

/** The latest RELEASED version: the one line in site/RELEASED_VERSION, changed when a release is published.
 *  The source tree's own version (common.sh) can be ahead of it, so it is not used. */
function readVersion() {
  const version = fs.readFileSync(path.join(SITE_DIR, 'RELEASED_VERSION'), 'utf8').trim();
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error(`site/RELEASED_VERSION is not a version: ${version}`);
  return version;
}

/** The Mac app's published disk image: its version and checksum, changed when a release is published. */
function readMapDownload() {
  const { version, sha256 } = JSON.parse(fs.readFileSync(path.join(SITE_DIR, 'map-download.json'), 'utf8'));
  if (!/^\d+\.\d+\.\d+$/.test(version ?? '') || !/^[0-9a-f]{64}$/.test(sha256 ?? '')) {
    throw new Error('site/map-download.json needs a version and a SHA-256 checksum');
  }
  return { version, sha256 };
}

/** The last commit date of a file, or null outside git or for an uncommitted file. */
function lastModified(repoPath, sourceRef) {
  try {
    const revision = sourceRef ? [`refs/tags/${sourceRef}`] : [];
    const out = execFileSync('git', ['log', '-1', '--format=%cI', ...revision, '--', repoPath], {
      cwd: REPO_DIR,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
    return out || null;
  } catch {
    return null;
  }
}

function loadWikiSources() {
  return fs
    .readdirSync(WIKI_DIR)
    .filter((name) => name.endsWith('.md'))
    .map((name) => {
      const source = `site/wiki/${name}`;
      const { data, body } = parseFrontMatter(fs.readFileSync(path.join(WIKI_DIR, name), 'utf8'));
      if (!data.title || !data.description) {
        throw new Error(`${source}: front matter needs a title and a description`);
      }
      return {
        kind: 'wiki',
        section: name === 'quick-start.md' ? 'quick-start' : 'wiki',
        source,
        url: `/wiki/${name.replace(/\.md$/, '')}/`,
        title: data.title,
        description: data.description,
        order: Number(data.order ?? 999),
        body,
        showDescription: true,
      };
    })
    .sort((a, b) => a.order - b.order);
}

function loadReferenceSources(sourceRef) {
  const docs = REFERENCE_DOCS.map((doc) => ({ ...doc, kind: 'doc', section: 'docs', sourceRef, body: readRepo(doc.source) }));
  const adrs = fs
    .readdirSync(path.join(REPO_DOCS_DIR, ADR_DIR))
    .filter((name) => name.endsWith('.md') && !ADR_SKIP.includes(name))
    .sort()
    .map((name) => ({
      kind: 'doc',
      section: 'docs',
      isAdr: true,
      source: `${ADR_DIR}/${name}`,
      sourceRef,
      url: `/docs/adr/${name.replace(/\.md$/, '')}/`,
      body: readRepo(`${ADR_DIR}/${name}`),
    }));
  return { docs, adrs };
}

function crumbsFor(page) {
  if (page.kind === 'notes' || page.kind === 'download') return [HOME_CRUMB, page];
  if (page.kind === 'wiki') return [HOME_CRUMB, { title: 'Wiki', url: '/wiki/' }, page];
  const trail = [HOME_CRUMB, { title: 'Reference', url: '/docs/' }];
  if (page.isAdr) trail.push({ title: 'Decisions', url: '/docs/adr/' });
  return [...trail, page];
}

/** The first paragraph long enough to describe the page; an ADR opens with a "Date, Status" line that is not one. */
function describe(paragraphs, fallback) {
  const candidate = paragraphs.find((text) => text.length >= DESCRIPTION_MIN && !text.startsWith('Date:'));
  return truncate(candidate ?? fallback);
}

/** Render one Markdown source into a full page object (not yet written). */
function diagramSize(url) {
  if (!url.startsWith(SITE.base + '/assets/diagrams/')) return null;
  const svg = readRepo('docs/diagrams/' + path.basename(url));
  const viewBox = /viewBox="0 0 (\d+) (\d+)"/.exec(svg);
  return viewBox && { width: viewBox[1], height: viewBox[2] };
}

function buildPage(sourcePage, routes) {
  const resolver = createLinkResolver({
    sourcePath: sourcePage.source,
    routes,
    base: SITE.base,
    blobUrl: `${SITE.repoUrl}/blob/${sourcePage.sourceRef ?? SITE.branch}`,
    assetDirs: ASSET_DIRS,
  });
  const rendered = renderMarkdown(sourcePage.body, { ...resolver, imageSize: diagramSize });
  const title = sourcePage.title ?? rendered.title;
  const page = {
    ...sourcePage,
    title,
    navTitle: sourcePage.navTitle ?? title.split(':')[0],
    metaTitle: truncate(title, META_TITLE_MAX),
    description: sourcePage.description ?? describe(rendered.paragraphs, title),
    html: rendered.html,
    headings: rendered.headings,
    links: rendered.links,
    modified: lastModified(sourcePage.source, sourcePage.sourceRef),
  };
  const crumbs = crumbsFor(page);
  const jsonLd = [articleJsonLd(SITE, page), breadcrumbJsonLd(SITE, crumbs)];
  if (page.url === '/wiki/faq/') jsonLd.push(faqJsonLd(extractFaq(sourcePage.body)));
  return { ...page, crumbs, jsonLd };
}

function withNeighbours(pages) {
  return pages.map((page, index) => ({ ...page, prev: pages[index - 1], next: pages[index + 1] }));
}

function indexPage({ url, section, title, description, intro, groups }) {
  const crumbs = [HOME_CRUMB, { title, url }];
  return {
    kind: 'index',
    section,
    url,
    title,
    description,
    crumbs,
    jsonLd: [breadcrumbJsonLd(SITE, crumbs)],
    body: renderIndexBody({ site: SITE, title, intro, groups, crumbs }),
  };
}

function buildAssets() {
  const { desktop, phone } = screenshotSizes;
  const css = CSS_FILES.map((name) => fs.readFileSync(path.join(SITE_DIR, 'assets/css', name), 'utf8'))
    .join('\n')
    .replace('{{desktop-screenshot-ratio}}', `${desktop.width} / ${desktop.height}`)
    .replace('{{phone-screenshot-ratio}}', `${phone.width} / ${phone.height}`);
  const js = fs.readFileSync(path.join(SITE_DIR, 'assets/js/site.js'), 'utf8');
  writeDist('assets/site.css', css.replaceAll('{{base}}', SITE.base));
  writeDist('assets/site.js', js);
  for (const font of FONT_FILES) {
    fs.cpSync(path.join(SITE_DIR, 'node_modules', font), path.join(DIST_DIR, 'assets/fonts', path.basename(font)));
  }
  // The OFL asks that its licence text travels with the fonts: copy each package's own LICENSE next to them.
  for (const [pkg, name] of Object.entries(FONT_LICENSES)) {
    fs.cpSync(path.join(SITE_DIR, 'node_modules', pkg, 'LICENSE'), path.join(DIST_DIR, 'assets/fonts', name));
  }
  fs.cpSync(path.join(SITE_DIR, 'assets/img'), path.join(DIST_DIR, 'assets/img'), { recursive: true });
  // Files served from the site root exactly as they are, such as a search engine's ownership proof.
  fs.cpSync(path.join(SITE_DIR, 'static'), DIST_DIR, { recursive: true });
  for (const [repoDir, siteDir] of Object.entries(ASSET_DIRS)) {
    for (const name of fs.readdirSync(path.join(REPO_DOCS_DIR, repoDir))) {
      if (name.endsWith('.svg')) fs.cpSync(path.join(REPO_DOCS_DIR, repoDir, name), path.join(DIST_DIR, siteDir, name));
    }
  }
  return createHash('sha256').update(css).update(js).digest('hex').slice(0, 10);
}

/** Internal links that lead to no page or file. An anchor that is missing is a warning. */
function checkLinks(pages) {
  const byUrl = new Map(pages.map((page) => [page.url, page]));
  const broken = [];
  const staleAnchors = [];
  for (const page of pages) {
    for (const link of page.links ?? []) {
      if (!link.startsWith(`${SITE.base}/`)) continue;
      const [target, hash] = link.slice(SITE.base.length).split('#');
      const targetPage = byUrl.get(target);
      if (!targetPage) {
        if (!fs.existsSync(path.join(DIST_DIR, target))) broken.push(`${page.source}: ${link}`);
      } else if (hash && targetPage.headings && !targetPage.headings.some((h) => h.id === hash)) {
        staleAnchors.push(`${page.source}: ${link}`);
      }
    }
  }
  return { broken, staleAnchors };
}

function main() {
  const { files, pictures, invalid } = screenshots(features, {
    rough: process.env.WOLFMUX_ROUGH_DIR,
    requireVariants: true,
  });
  if (invalid.length) {
    console.error('Cannot build. Invalid final files in site/screenshots/\n' + invalid.join('\n'));
    process.exitCode = 1;
    return;
  }
  fs.rmSync(DIST_DIR, { recursive: true, force: true });
  const version = readVersion();
  const assetVersion = buildAssets();

  const wikiSources = loadWikiSources();
  const { docs: docSources, adrs: adrSources } = loadReferenceSources(RELEASE_DOCS_DIR ? `v${version}` : undefined);
  const routes = new Map([...docSources, ...adrSources].map((page) => [page.source, page.url]));

  const wiki = withNeighbours(wikiSources.map((page) => buildPage(page, routes)));
  const docs = docSources.map((page) => buildPage(page, routes));
  const adrs = withNeighbours(adrSources.map((page) => buildPage(page, routes)));
  const nav = { wiki, docs };

  for (const [filename, source] of Object.entries(files)) {
    fs.cpSync(source, path.join(DIST_DIR, 'assets/screenshots', filename));
  }
  const { data, body } = parseFrontMatter(fs.readFileSync(path.join(SITE_DIR, 'release-notes.md'), 'utf8'));
  const draft = data.draft !== 'false';
  const notes = buildPage({
    kind: 'notes', url: '/release-notes/', source: 'site/release-notes.md',
    body, noindex: draft,
  }, routes);
  notes.body = renderIndexBody({
    site: SITE, title: notes.title, html: notes.html, groups: [], crumbs: notes.crumbs,
  });
  const mapDownload = readMapDownload();
  const downloadSource = parseFrontMatter(fs.readFileSync(path.join(SITE_DIR, 'download.md'), 'utf8'));
  const download = buildPage({
    kind: 'download', url: '/download/', source: 'site/download.md',
    title: downloadSource.data.title,
    description: downloadSource.data.description,
    body: downloadSource.body.replaceAll('@VERSION@', mapDownload.version).replaceAll('@SHA256@', mapDownload.sha256),
  }, routes);
  download.body = renderIndexBody({
    site: SITE, title: download.title, html: download.html, groups: [], crumbs: download.crumbs,
  });
  const releaseUrl = draft ? SITE.repoUrl + '/releases' : SITE.base + notes.url;
  const home = {
    kind: 'home',
    section: 'home',
    url: '/',
    title: SITE.homeTitle,
    description: SITE.description,
    jsonLd: [softwareJsonLd(SITE, version), websiteJsonLd(SITE)],
    body: renderHome({ site: SITE, flags: features, pictures, releaseUrl }),
  };
  const wikiIndex = indexPage({
    url: '/wiki/',
    section: 'wiki',
    title: 'Wolfmux wiki',
    description:
      'Guides to Wolfmux: install it, start your first AI team, pick models, turn on the delivery loop, keep the disk clean and fix common problems.',
    intro:
      'Task-sized guides, each written to stand alone. Start with installation and the quick start; the rest can be read in any order.',
    groups: [{ pages: wiki }],
  });
  const docsIndex = indexPage({
    url: '/docs/',
    section: 'docs',
    title: 'Wolfmux reference',
    description:
      'The full Wolfmux documentation, rendered from the repository: usage, setup, architecture, security, troubleshooting and every architecture decision record.',
    intro:
      'These pages are the repository\'s own documentation, rendered as it is on the main branch. They are longer and more exact than the wiki.',
    groups: [
      { pages: docs },
      { heading: 'Architecture decision records', pages: adrs },
    ],
  });
  const notFound = {
    kind: 'index',
    section: '',
    url: '/404.html',
    title: 'Page not found',
    description: 'This page does not exist. The wiki and the reference list every page of the Wolfmux site.',
    noindex: true,
    body: renderNotFoundBody({ site: SITE }),
  };

  const docPages = [...wiki, ...docs, ...adrs].map((page) => ({ ...page, body: renderDocBody({ site: SITE, page, nav }) }));
  const pages = [home, capabilitiesPage(SITE), wikiIndex, docsIndex, ...docPages, notes, download, notFound];
  const indexable = pages.filter((page) => !page.noindex);
  for (const page of pages) {
    const html = renderShell({ site: SITE, page, version, assetVersion, body: page.body });
    writeDist(page.url.endsWith('/') ? `${page.url}index.html` : page.url, html);
  }

  writeDist('sitemap.xml', sitemapXml(SITE, indexable));
  writeDist('robots.txt', robotsTxt(SITE));
  writeDist('.nojekyll', '');
  // The Mac app reads this file when you choose Check for Updates.
  writeDist('download/version.txt', `${mapDownload.version}\n`);

  const { broken, staleAnchors } = checkLinks([...docPages, notes, download]);
  for (const line of staleAnchors) console.warn(`anchor not found  ${line}`);
  if (broken.length > 0) {
    for (const line of broken) console.error(`broken link  ${line}`);
    process.exitCode = 1;
  }
  console.log(`built ${pages.length} pages (v${version}) into ${path.relative(process.cwd(), DIST_DIR) || '.'}`);
}

main();
