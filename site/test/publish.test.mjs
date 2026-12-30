import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const siteDir = fileURLToPath(new URL('../', import.meta.url));
const pagesRef = 'refs/heads/gh-pages';
const identity = 'Ammar Farooqi <18566821+ammarfarooqi@users.noreply.github.com>';
const syntheticSecret = 'synthetic-publish-secret';

function fixture(t, { existing = true, localHelper = true } = {}) {
  const root = fs.mkdtempSync(path.join(siteDir, 'node_modules', 'publish-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const repo = path.join(root, 'source');
  const remote = path.join(root, 'remote.git');
  const bin = path.join(root, 'bin');
  const deploy = path.join(repo, 'site/deploy');
  const distGit = path.join(repo, 'site/dist/.git');
  const authLog = path.join(root, 'auth.log');
  const gitPath = execFileSync('which', ['git'], { encoding: 'utf8' }).trim();
  const env = {
    ...process.env,
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_CONFIG_GLOBAL: path.join(root, 'gitconfig'),
    GIT_TERMINAL_PROMPT: '0',
    GIT_AUTHOR_NAME: 'Fixture Author',
    GIT_AUTHOR_EMAIL: 'fixture-author@example.invalid',
    GIT_COMMITTER_NAME: 'Fixture Committer',
    GIT_COMMITTER_EMAIL: 'fixture-committer@example.invalid',
  };
  delete env.GIT_CONFIG_COUNT;
  delete env.GIT_CONFIG_PARAMETERS;
  const git = (...args) => execFileSync(gitPath, args, { env, encoding: 'utf8' }).trim();
  const source = (...args) => git('-C', repo, ...args);
  const bare = (...args) => git('--git-dir', remote, ...args);

  fs.mkdirSync(deploy, { recursive: true });
  fs.mkdirSync(bin);
  fs.copyFileSync(path.join(siteDir, 'deploy/publish.sh'), path.join(deploy, 'publish.sh'));
  fs.writeFileSync(path.join(deploy, 'build-release.sh'), `set -euo pipefail
mkdir -p "$PUBLISH_TEST_SOURCE/site/dist"
printf 'test site\\n' > "$PUBLISH_TEST_SOURCE/site/dist/index.html"
if [ -n "$PUBLISH_TEST_DRAFT" ]; then
  mkdir -p "$PUBLISH_TEST_SOURCE/site/dist/release-notes"
  printf '%s\\n' "$PUBLISH_TEST_DRAFT" > "$PUBLISH_TEST_SOURCE/site/dist/release-notes/index.html"
fi
if [ -n "$PUBLISH_TEST_ADVANCE" ]; then
  "$PUBLISH_TEST_GIT" --git-dir "$PUBLISH_TEST_REMOTE" update-ref ${pagesRef} "$PUBLISH_TEST_ADVANCE"
fi
`);
  // Isolate the already-tested build checks from the network.
  const check = 'check-publish-content.mjs';
  const checkPath = path.join(siteDir, 'deploy', check);
  if (fs.existsSync(checkPath)) fs.copyFileSync(checkPath, path.join(deploy, check));
  fs.writeFileSync(path.join(bin, 'node'), '#!/bin/sh\ncase "$1" in\n  */check-publish-content.mjs) exec "$PUBLISH_TEST_NODE" "$@" ;;\nesac\n', { mode: 0o755 });
  // The bare remote needs no credentials. Ask Git which helper it would use for HTTPS.
  fs.writeFileSync(path.join(bin, 'git'), `#!/bin/sh
set -eu
case "$1" in
  ls-remote|push)
    credential=$(printf 'protocol=https\\nhost=fixture.invalid\\n\\n' | "$PUBLISH_TEST_GIT" credential fill)
    username=$(printf '%s\\n' "$credential" | sed -n 's/^username=//p')
    printf '%s %s\\n' "$1" "$username" >> "$PUBLISH_TEST_AUTH_LOG"
    printf '%s\\n' '${syntheticSecret}' >&2
    ;;
esac
exec "$PUBLISH_TEST_GIT" "$@"
`, { mode: 0o755 });

  git('init', '-q', repo);
  git('init', '--bare', '-q', remote);
  source('remote', 'add', 'origin', remote);
  const helper = (username) =>
    `!f() { if [ "$1" = get ]; then printf 'username=${username}\\npassword=${syntheticSecret}\\n'; fi; }; f`;
  git('config', '--file', env.GIT_CONFIG_GLOBAL, 'credential.helper', helper('global-publisher'));
  if (localHelper) source('config', '--local', 'credential.helper', helper('local-publisher'));
  source('add', 'site/deploy');
  source('commit', '-qm', 'Seed site deploy');
  if (existing) source('push', '-q', 'origin', `HEAD:${pagesRef}`);
  source('commit', '--allow-empty', '-qm', 'Concurrent update');
  source('push', '-q', 'origin', 'HEAD:refs/heads/competing-update');
  const concurrent = source('rev-parse', 'HEAD');

  const run = ({ advance = false, draft = '' } = {}) => spawnSync('bash', ['-x', 'site/deploy/publish.sh'], {
    cwd: repo,
    encoding: 'utf8',
    env: {
      ...env,
      PATH: `${bin}${path.delimiter}${env.PATH}`,
      PUBLISH_TEST_GIT: gitPath,
      PUBLISH_TEST_NODE: process.execPath,
      PUBLISH_TEST_SOURCE: repo,
      PUBLISH_TEST_REMOTE: remote,
      PUBLISH_TEST_AUTH_LOG: authLog,
      PUBLISH_TEST_ADVANCE: advance ? concurrent : '',
      PUBLISH_TEST_DRAFT: draft,
    },
  });
  return { bare, concurrent, distGit, authLog, run };
}

for (const [marker, draft] of [
  ['vNEXT', '<a href="https://example.invalid/releases/tag/vNEXT">Release</a>'],
  ['DATE', '<h2>Next release · DATE</h2>'],
  ['DRAFT', '<!-- DRAFT until merged -->'],
]) {
  test('publish refuses built content containing ' + marker, (t) => {
    const { bare, distGit, authLog, run } = fixture(t);
    const before = bare('rev-parse', pagesRef);
    const result = run({ draft });
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, /release-notes\/index\.html/);
    assert.ok(result.stderr.includes(marker), result.stderr);
    assert.doesNotMatch(fs.readFileSync(authLog, 'utf8'), /^push /m);
    assert.equal(bare('rev-parse', pagesRef), before);
    assert.ok(!fs.existsSync(distGit));
  });
}

test('publish uses the checkout credential helper and the no-reply identity', (t) => {
  const { bare, distGit, authLog, run } = fixture(t);
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.equal(fs.readFileSync(authLog, 'utf8'), 'ls-remote local-publisher\npush local-publisher\n');
  assert.equal(bare('log', '-1', '--format=%an <%ae>%n%cn <%ce>', pagesRef), `${identity}\n${identity}`);
  assert.equal(bare('show', `${pagesRef}:index.html`), 'test site');
  assert.ok(!fs.existsSync(distGit));
  assert.ok(!`${result.stdout}${result.stderr}`.includes(syntheticSecret));
});

test('publish protects a concurrent Pages update and cleans up after a rejected push', (t) => {
  const { bare, concurrent, distGit, run } = fixture(t);
  const result = run({ advance: true });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /could not push gh-pages/);
  assert.equal(bare('rev-parse', pagesRef), concurrent);
  assert.ok(!fs.existsSync(distGit));
  assert.ok(!`${result.stdout}${result.stderr}`.includes(syntheticSecret));
});

test('publish can create gh-pages with the default helper when the checkout has none', (t) => {
  const { bare, distGit, authLog, run } = fixture(t, { existing: false, localHelper: false });
  const result = run();
  assert.equal(result.status, 0, result.stderr);
  assert.equal(fs.readFileSync(authLog, 'utf8'), 'ls-remote global-publisher\npush global-publisher\n');
  assert.equal(bare('show', `${pagesRef}:index.html`), 'test site');
  assert.ok(!fs.existsSync(distGit));
});
