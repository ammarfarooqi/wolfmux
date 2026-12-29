import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const siteDir = fileURLToPath(new URL('../', import.meta.url));
const script = 'deploy/sync-released-version.mjs';
const stable = { tag_name: 'v1.2.3', draft: false, prerelease: false };

function fixture(t) {
  const root = fs.mkdtempSync(path.join(siteDir, 'node_modules', 'released-version-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const site = path.join(root, 'site');
  for (const file of [script, 'config.mjs', 'positioning.mjs']) {
    fs.cpSync(path.join(siteDir, file), path.join(site, file));
  }
  const versionFile = path.join(site, 'RELEASED_VERSION');
  const readVersion = () => fs.readFileSync(versionFile, 'utf8');
  fs.writeFileSync(versionFile, '1.2.3\n');

  // Replace fetch in the child process so no test can reach GitHub.
  const fake = path.join(root, 'fake-release.mjs');
  fs.writeFileSync(fake, `
globalThis.fetch = async (url, options) => {
  if (url !== 'https://api.github.com/repos/ammarfarooqi/wolfmux/releases/latest') {
    throw new Error('Unexpected release endpoint ' + url);
  }
  const authorization = new Headers(options.headers).get('authorization');
  const token = process.env.GITHUB_TOKEN;
  if (authorization !== (token ? 'Bearer ' + token : null)) {
    throw new Error('Unexpected Authorization header');
  }
  const { release, status, fetchError } = JSON.parse(process.env.WOLFMUX_TEST_RELEASE);
  if (fetchError) throw new Error('Synthetic fetch failure with ' + authorization);
  return Response.json(release, { status });
};
`);
  const run = (release, args, { status = 200, token, fetchError, fromRoot = false } = {}) => {
    const env = { ...process.env, WOLFMUX_TEST_RELEASE: JSON.stringify({ release, status, fetchError }) };
    delete env.GITHUB_TOKEN;
    if (token) env.GITHUB_TOKEN = token;
    return spawnSync(process.execPath, ['--import', fake, fromRoot ? `site/${script}` : script, ...args], {
      cwd: fromRoot ? root : site,
      encoding: 'utf8',
      env,
    });
  };
  return { readVersion, run };
}

test('the version check accepts a matching published release', (t) => {
  const { readVersion, run } = fixture(t);
  const result = run(stable, ['--check']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(readVersion(), '1.2.3\n');
});

test('the version check refuses a mismatch and the sync command updates the file', (t) => {
  const { readVersion, run } = fixture(t);
  const latest = { ...stable, tag_name: 'v1.2.4' };
  for (const fromRoot of [true, false]) {
    const check = run(latest, ['--check'], { fromRoot });
    const scriptPath = fromRoot ? `site/${script}` : script;
    assert.equal(check.status, 1);
    assert.match(check.stderr, /records 1\.2\.3.*release is 1\.2\.4/);
    assert.ok(check.stderr.includes(`Run \`node '${scriptPath}'\`.`), check.stderr);
    assert.equal(readVersion(), '1.2.3\n');
  }

  const sync = run(latest, []);
  assert.equal(sync.status, 0, sync.stderr);
  assert.equal(readVersion(), '1.2.4\n');
});

test('an unreadable release fails both modes and preserves the version file', (t) => {
  const { readVersion, run } = fixture(t);
  for (const args of [['--check'], []]) {
    const result = run({}, args, { status: 503 });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /Cannot read the latest published Wolfmux release.*HTTP 503/);
  }
  assert.equal(readVersion(), '1.2.3\n');
});

test('draft and prerelease records are ineligible for the version badge', (t) => {
  const { readVersion, run } = fixture(t);
  for (const flag of ['draft', 'prerelease']) {
    const result = run({ ...stable, tag_name: 'v1.2.4', [flag]: true }, []);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /GitHub returned an ineligible release/);
  }
  assert.equal(readVersion(), '1.2.3\n');
});

test('the version check uses an optional token and redacts it from request errors', (t) => {
  const { run } = fixture(t);
  const token = 'synthetic-release-token';
  for (const optionalToken of [undefined, token]) {
    const result = run(stable, ['--check'], { token: optionalToken });
    assert.equal(result.status, 0, result.stderr);
  }
  const result = run(stable, ['--check'], { token, fetchError: true });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Synthetic fetch failure/);
  assert.ok(!`${result.stdout}${result.stderr}`.includes(token));
});

test('both publish entry points check the released version before building or publishing', () => {
  const entryPoints = [
    {
      file: 'deploy/publish.sh',
      check: 'node "$SITE_DIR/deploy/sync-released-version.mjs" --check',
      actions: ['bash "$SITE_DIR/deploy/build-release.sh"', 'git push '],
    },
    {
      file: 'deploy/pages.workflow.yml',
      check: [
        '      - run: node deploy/sync-released-version.mjs --check',
        '        working-directory: site',
        '        env:',
        '          GITHUB_TOKEN: ${{ github.token }}',
      ].join('\n'),
      actions: ['run: npm run build', 'uses: actions/deploy-pages@'],
    },
  ];
  for (const { file, check, actions } of entryPoints) {
    const source = fs.readFileSync(path.join(siteDir, file), 'utf8');
    const checkIndex = source.indexOf(check);
    assert.ok(checkIndex >= 0, `${file} must run the version check`);
    for (const action of actions) {
      assert.ok(source.indexOf(action) > checkIndex, `${file} must check the version before ${action}`);
    }
  }
});
