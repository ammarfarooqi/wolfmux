// Works the page for test_github_page.py: each state the real server gives for the accounts, and the page's words for it.
const assert = require('node:assert/strict');
const { createInterface } = require('node:readline');
const { chromium } = require('playwright');
const { openMapSearch } = require('./map-search-page.cjs');

const [url, theme] = process.argv.slice(2);
const ISLANDS = theme === 'islands';
const DRAWER = ISLANDS ? '.wm-alert-drawer' : '.bay-drawer';
const SHOP = 'example-org/shop';

const answers = createInterface({ input: process.stdin })[Symbol.asyncIterator]();
async function ask(words) {
  console.log('do ' + words);
  assert.equal((await answers.next()).value, 'done');
}

async function main() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    page.setDefaultTimeout(20000);
    const errors = [];
    page.on('pageerror', (error) => errors.push(error.message));

    // What the server itself sends to the page: [on, state, state of the repository, login, login_source].
    async function served(...wanted) {
      let last;
      await page.waitForResponse(async (response) => {
        if (!response.url().includes('/api/snapshot')) return false;
        const { on, state, repos } = (await response.json()).github;
        const [repo] = repos;
        last = JSON.stringify([on, state, repo?.state, repo?.login, repo?.login_source]);
        return last === JSON.stringify(wanted);
      }).catch((error) => { throw new Error(`wanted ${JSON.stringify(wanted)}, last ${last}: ${error.message}`); });
    }
    const attention = page.getByRole('button', { name: /^What needs me / });
    const indicator = attention.locator('.map-questions-alert-indicator:not([hidden])');
    const drawer = page.locator(DRAWER).filter({ visible: true });
    async function warned(text) {
      await indicator.waitFor({ state: 'attached' });
      if (!await drawer.count()) {
        await attention.click();
        await page.getByRole('dialog', { name: 'What needs me' })
          .getByRole('button', { name: /^Approvals and alerts / }).click();
      }
      await drawer.getByText(text, { exact: true }).first().waitFor();
    }

    // Nothing is set, and only the second account can read the repository.
    await page.goto(url.replace('/#', '/?theme=' + theme + '#'));
    await served(true, 'ok', 'ok', 'two', 'detected');
    assert.equal(await indicator.count(), 0, 'on by default, and nothing to warn about');

    await ask('settings two');
    await served(true, 'ok', 'ok', 'two', 'set');
    assert.equal(await indicator.count(), 0);

    await ask('settings one');
    await served(true, 'ok', 'no_access', null, null);
    await warned(`The GitHub account you chose cannot see ${SHOP}.`);

    await ask('says two none');
    await ask('settings default');
    await served(true, 'ok', 'no_account', null, null);
    await warned(`No GitHub account signed in on this Mac can see ${SHOP}.`);

    await ask('settings broken');
    await served(false, 'bad_settings', undefined, undefined, undefined);
    await warned('GitHub alerts are off because the settings are invalid. Check GitHub settings on this Mac.');

    await ask('says one expired');
    await ask('settings default');
    await served(true, 'ok', 'expired', null, null);
    await warned('The GitHub sign-in of one has expired. Run gh auth login on this Mac.');

    await ask('settings broken');
    await served(false, 'bad_settings', undefined, undefined, undefined);
    await ask('says one none');
    await ask('accounts none');
    await ask('settings default');
    await served(true, 'no_login', 'not_known_yet', null, null);
    await warned('No GitHub account is signed in on this Mac. Sign in with gh auth login.');

    // Signed in again: found without a word in the settings, and the warning goes.
    await ask('says two quiet');
    await ask('accounts all');
    await served(true, 'ok', 'ok', 'two', 'detected');
    await indicator.waitFor({ state: 'detached' });
    await page.keyboard.press('Escape');
    const search = await openMapSearch(page);
    // The pull request has an agent, so it is on the agent's card; the directory says that the repository was read.
    const directory = search.locator('.map-github-directory');
    await directory.locator('.map-github-row').filter({ hasText: SHOP }).filter({ hasText: 'Checked' }).waitFor();
    assert.equal(await directory.getByText('No agent branch has an open pull request.').count(), 0);

    assert.deepEqual(errors, []);
    console.log('passed');
  } finally {
    await browser.close();
  }
}

main().then(() => process.exit(0), (error) => {
  console.error(error);
  process.exit(1);
});
