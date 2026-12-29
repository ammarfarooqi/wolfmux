import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { SITE } from '../config.mjs';

const versionFile = new URL('../RELEASED_VERSION', import.meta.url);
const scriptPath = path.relative(process.cwd(), fileURLToPath(import.meta.url));
const syncCommand = `node '${scriptPath.replaceAll("'", "'\\''")}'`;
const repository = new URL(SITE.repoUrl).pathname;
const endpoint = `https://api.github.com/repos${repository}/releases/latest`;
const githubToken = process.env.GITHUB_TOKEN;

async function readPublishedVersion() {
  const headers = { Accept: 'application/vnd.github+json' };
  if (githubToken) headers.Authorization = `Bearer ${githubToken}`;
  try {
    const response = await fetch(endpoint, {
      headers,
      signal: AbortSignal.timeout(10_000),
    });
    if (!response.ok) throw new Error(`GitHub returned HTTP ${response.status}.`);
    // GitHub's latest-release endpoint excludes drafts and prereleases.
    const { tag_name: tag, draft, prerelease } = await response.json();
    if (draft !== false || prerelease !== false) throw new Error('GitHub returned an ineligible release.');
    if (typeof tag !== 'string' || !/^v?\d+\.\d+\.\d+$/.test(tag)) {
      throw new Error('GitHub returned an invalid release tag.');
    }
    return tag.replace(/^v/, '');
  } catch (error) {
    throw new Error(`Cannot read the latest published Wolfmux release. ${error.message}`);
  }
}

function writeVersion(version) {
  const directory = fs.mkdtempSync(new URL('../.released-version-', import.meta.url));
  try {
    const temporaryFile = path.join(directory, 'RELEASED_VERSION');
    fs.writeFileSync(temporaryFile, `${version}\n`);
    fs.renameSync(temporaryFile, versionFile);
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
}

async function main(args) {
  const check = args.length === 1 && args[0] === '--check';
  if (args.length && !check) throw new Error(`Usage: ${syncCommand} [--check]`);
  const published = await readPublishedVersion();
  if (check) {
    const recorded = fs.readFileSync(versionFile, 'utf8').trim();
    if (recorded !== published) {
      throw new Error(`Cannot publish. site/RELEASED_VERSION records ${recorded}, and GitHub's latest published release is ${published}. Run \`${syncCommand}\`.`);
    }
    return;
  }
  writeVersion(published);
  console.log(`Updated site/RELEASED_VERSION to ${published}.`);
}

try {
  await main(process.argv.slice(2));
} catch (error) {
  console.error(githubToken ? error.message.replaceAll(githubToken, '[redacted]') : error.message);
  process.exitCode = 1;
}
