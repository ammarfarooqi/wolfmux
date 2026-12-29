// Serves site/dist the way GitHub Pages does, under the site's base path.
// Run: npm run preview
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { SITE } from './config.mjs';

const DIST_DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), 'dist');
const PORT = Number(process.env.PORT ?? 4173);
const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.avif': 'image/avif',
  '.webp': 'image/webp',
  '.woff2': 'font/woff2',
  '.xml': 'application/xml',
  '.txt': 'text/plain; charset=utf-8',
};

function resolveFile(urlPath) {
  if (!urlPath.startsWith(SITE.base)) return null;
  let relative;
  try {
    relative = decodeURIComponent(urlPath.slice(SITE.base.length)) || '/';
  } catch {
    return null; // a malformed % escape
  }
  const target = path.join(DIST_DIR, relative.endsWith('/') ? `${relative}index.html` : relative);
  if (!target.startsWith(DIST_DIR + path.sep) || !fs.existsSync(target) || fs.statSync(target).isDirectory()) return null;
  return target;
}

http
  .createServer((request, response) => {
    const { pathname } = new URL(request.url, 'http://localhost');
    const file = resolveFile(pathname);
    if (!file) {
      response.writeHead(404, { 'content-type': TYPES['.html'] });
      response.end(fs.readFileSync(path.join(DIST_DIR, '404.html')));
      return;
    }
    response.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream' });
    response.end(fs.readFileSync(file));
  })
  .listen(PORT, '127.0.0.1', function () {
    console.log(`http://127.0.0.1:${this.address().port}${SITE.base}/`);
  });
