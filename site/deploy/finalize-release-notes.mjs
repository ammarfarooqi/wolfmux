import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const [version, date, ...extra] = process.argv.slice(2);
const releaseDate = new Date(date);
if (extra.length || !/^v\d+\.\d+\.\d+$/.test(version ?? '') ||
    !/^\d{4}-\d{2}-\d{2}$/.test(date ?? '') || Number.isNaN(releaseDate.valueOf()) ||
    releaseDate.toISOString().slice(0, 10) !== date) {
  console.error('Usage: node site/deploy/finalize-release-notes.mjs vMAJOR.MINOR.PATCH YYYY-MM-DD');
  process.exit(1);
}

const notes = fileURLToPath(new URL('../release-notes.md', import.meta.url));
const draft = fs.readFileSync(notes, 'utf8');
const lines = draft.split('\n');
const heading = '## vNEXT · DATE';
if (!lines.includes(heading) || lines.some((line) => line.startsWith('## ' + version + ' · '))) {
  console.error('Expected a draft release heading and a version with no existing release notes.');
  process.exit(1);
}

const displayDate = releaseDate.toLocaleDateString('en-US', { dateStyle: 'long', timeZone: 'UTC' });
const final = draft.replace(heading, '## ' + version + ' · ' + displayDate).replaceAll(/\bvNEXT\b/g, version);
const workingDirectory = fs.mkdtempSync(path.join(path.dirname(notes), '.release-notes-'));
try {
  const file = path.join(workingDirectory, 'release-notes.md');
  fs.writeFileSync(file, final);
  fs.renameSync(file, notes);
} finally {
  fs.rmSync(workingDirectory, { recursive: true, force: true });
}
