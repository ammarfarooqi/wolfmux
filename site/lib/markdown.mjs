// Markdown to HTML for the site: GitHub-style heading ids, link rewriting,
// a table of contents, and the small text helpers the SEO tags need.
import path from 'node:path';
import { Marked, Renderer } from 'marked';

const DESCRIPTION_MAX = 155;

export function escapeHtml(text) {
  return String(text)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

/** Markdown inline source to plain text: `code`, **bold**, [text](url). */
export function plainText(markdown) {
  return String(markdown)
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/<[^>]+>/g, '')
    .replace(/[`*]/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

/** The id GitHub gives a heading, so anchors written for GitHub keep working. */
export function slugify(text) {
  return plainText(text)
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s_-]/gu, '')
    .replace(/\s/g, '-');
}

export function renderInlineText(text) {
  return text.split('`').map((part, index) => {
    if (index % 2 === 0) return escapeHtml(part);
    const words = part.split(' ').map((word) => `<span class="command-word">${escapeHtml(word)}</span>`);
    return `<code>${words.join(' ')}</code>`;
  }).join('');
}

/** A meta description: the text cut at a word, never mid-word. */
export function truncate(text, max = DESCRIPTION_MAX) {
  const clean = plainText(text);
  if (clean.length <= max) return clean;
  const cut = clean.slice(0, max - 1);
  return `${cut.slice(0, cut.lastIndexOf(' '))}…`;
}

/** `--- key: value ---` at the top of a file. Returns { data, body }. */
export function parseFrontMatter(source) {
  const match = /^---\n([\s\S]*?)\n---\n?/.exec(source);
  if (!match) return { data: {}, body: source };
  const data = {};
  for (const line of match[1].split('\n')) {
    const at = line.indexOf(':');
    if (at === -1) continue;
    data[line.slice(0, at).trim()] = line.slice(at + 1).trim().replace(/^["']|["']$/g, '');
  }
  return { data, body: source.slice(match[0].length) };
}

const isExternal = (href) => /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(href);

/**
 * Where a link written in a repository file points on the site.
 * `routes` maps a repository path to a site path; anything that has no page
 * goes to the file on GitHub.
 */
export function createLinkResolver({ sourcePath, routes, base, blobUrl, assetDirs = {} }) {
  const toRepoPath = (target) =>
    path.posix.normalize(path.posix.join(path.posix.dirname(sourcePath), target)).replace(/\/$/, '');

  const resolveLink = (href) => {
    if (!href || isExternal(href) || href.startsWith('#')) return href;
    if (href.startsWith('/')) return base + href;
    const [target, hash] = href.split('#');
    const suffix = hash ? `#${hash}` : '';
    const repoPath = toRepoPath(target);
    const route = routes.get(repoPath) ?? routes.get(`${repoPath}/README.md`);
    return route ? base + route + suffix : `${blobUrl}/${repoPath}${suffix}`;
  };

  const resolveImage = (href) => {
    if (!href || isExternal(href)) return href;
    if (href.startsWith('/')) return base + href;
    const repoPath = toRepoPath(href);
    const dir = path.posix.dirname(repoPath);
    return assetDirs[dir]
      ? `${base}${assetDirs[dir]}/${path.posix.basename(repoPath)}`
      : `${blobUrl}/${repoPath}?raw=true`;
  };

  return { resolveLink, resolveImage };
}

function uniqueId(base, seen) {
  const count = seen.get(base) ?? 0;
  seen.set(base, count + 1);
  return count === 0 ? base : `${base}-${count}`;
}

function buildRenderer({ resolveLink, resolveImage, imageSize, headings, links }) {
  const renderer = new Renderer();
  const seen = new Map();

  renderer.heading = function heading({ tokens, depth, text }) {
    const id = uniqueId(slugify(text), seen);
    headings.push({ depth, id, text: plainText(text) });
    const inner = this.parser.parseInline(tokens);
    return `<h${depth} id="${id}"><a class="anchor" href="#${id}">${inner}</a></h${depth}>\n`;
  };

  renderer.link = function link({ href, title, tokens }) {
    const url = resolveLink(href);
    links.push(url);
    const titleAttr = title ? ` title="${escapeHtml(title)}"` : '';
    const rel = isExternal(url) ? ' rel="noopener"' : '';
    return `<a href="${escapeHtml(url)}"${titleAttr}${rel}>${this.parser.parseInline(tokens)}</a>`;
  };

  renderer.image = function image({ href, text }) {
    const url = resolveImage(href);
    const size = imageSize(url);
    const dimensions = size ? ` width="${size.width}" height="${size.height}"` : '';
    return `<img src="${escapeHtml(url)}"${dimensions} alt="${escapeHtml(text)}" loading="lazy" decoding="async">`;
  };

  renderer.table = function table(token) {
    const html = Renderer.prototype.table.call(this, token);
    return `<div class="table-scroll" tabindex="0" role="region" aria-label="Table">${html}</div>\n`;
  };

  return renderer;
}

/**
 * Render one Markdown document.
 * Returns the HTML, the headings (for the table of contents), every link
 * (for the broken-link check), the title taken from a leading H1 and the
 * paragraphs as plain text (`lead` is the first).
 */
export function renderMarkdown(source, { resolveLink = (h) => h, resolveImage = (h) => h, imageSize = () => null } = {}) {
  const headings = [];
  const links = [];
  const marked = new Marked({ gfm: true });
  marked.use({ renderer: buildRenderer({ resolveLink, resolveImage, imageSize, headings, links }) });

  const tokens = marked.lexer(source);
  const firstContent = tokens.findIndex((token) => token.type !== 'space');
  let title = null;
  if (firstContent !== -1 && tokens[firstContent].type === 'heading' && tokens[firstContent].depth === 1) {
    title = plainText(tokens[firstContent].text);
    tokens.splice(firstContent, 1);
  }
  const paragraphs = tokens.filter((token) => token.type === 'paragraph').map((token) => plainText(token.text));

  return {
    html: marked.parser(tokens),
    headings,
    links,
    title,
    lead: paragraphs[0] ?? '',
    paragraphs,
  };
}
