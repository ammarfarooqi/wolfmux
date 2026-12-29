// Run with node --experimental-vm-modules --test <this file>.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { createContext, SourceTextModule, SyntheticModule } from 'node:vm';

const script = await readFile(new URL('../main.js', import.meta.url), 'utf8');
const archipelagoImports = ['./themes/archipelago.js', './themes/coast/panel.js'];
const interfaceUrl = 'http://127.0.0.1/assets/themes/coast/interface.css';

async function startPage(search, { missingModule, missingStylesheet = false } = {}) {
  const chosen = { imports: [], sheets: [] };
  const context = createContext({
    URL,
    URLSearchParams,
    sessionStorage: { getItem: () => null },
    window: { location: { search, hash: '' }, addEventListener() {} },
    document: {
      hidden: true,
      querySelector: (selector) => ({ selector }),
      addEventListener() {},
      documentElement: { style: { setProperty() {} } },
      createElement(tag) {
        assert.equal(tag, 'link');
        const element = new EventTarget();
        element.remove = () => chosen.sheets.splice(chosen.sheets.indexOf(element.href), 1);
        return element;
      },
      head: {
        append(element) {
          chosen.sheets.push(element.href);
          queueMicrotask(() => element.dispatchEvent(new Event(missingStylesheet ? 'error' : 'load')));
        },
      },
    },
  });
  const exports = new Map([
    ['./scene/index.js', { createScene(_host, { theme }) { chosen.theme = theme.name; return {}; } }],
    ['./themes/islands.js', { name: 'islands', palette: {} }],
    ['./themes/placeholder.js', { name: 'placeholder', palette: {} }],
    ['./themes/archipelago.js', { name: 'archipelago', palette: {}, createWorld() {} }],
    ['./ui/index.js', { createPanel() { chosen.panel = 'default'; return {}; } }],
    ['./themes/coast/panel.js', { createPanel() { chosen.panel = 'coast'; return {}; } }],
  ]);

  function fixtureModule(specifier) {
    const bindings = exports.get(specifier);
    assert.ok(bindings, `Unexpected module: ${specifier}`);
    return new SyntheticModule(Object.keys(bindings), function () {
      for (const [name, value] of Object.entries(bindings)) this.setExport(name, value);
    }, { context, identifier: specifier });
  }

  const main = new SourceTextModule(script, {
    context,
    initializeImportMeta(meta) { meta.url = 'http://127.0.0.1/assets/main.js'; },
    async importModuleDynamically(specifier) {
      chosen.imports.push(specifier);
      if (specifier === missingModule) throw new Error('Fixture module unavailable');
      const child = fixtureModule(specifier);
      await child.link(fixtureModule);
      await child.evaluate();
      return child;
    },
  });
  await main.link(fixtureModule);
  await main.evaluate();
  return chosen;
}

for (const search of ['', '?theme=', '?theme=archipelago', '?theme=unknown', '?theme=__proto__']) {
  test(`${search || 'no theme'} starts Archipelago using the fixed assets`, async () => {
    assert.deepEqual(await startPage(search), {
      theme: 'archipelago', panel: 'coast', imports: archipelagoImports, sheets: [interfaceUrl],
    });
  });
}

for (const theme of ['islands', 'placeholder']) {
  test(`explicit ${theme} keeps its own panel and skips the Coast assets`, async () => {
    assert.deepEqual(await startPage(`?theme=${theme}`), {
      theme, panel: 'default', imports: [], sheets: [],
    });
  });
}

for (const missingModule of archipelagoImports) {
  test(`unavailable ${missingModule} starts Islands`, async () => {
    assert.deepEqual(await startPage('', { missingModule }), {
      theme: 'islands', panel: 'default', imports: archipelagoImports, sheets: [],
    });
  });
}

test('unavailable Coast stylesheet starts Islands without keeping the failed link', async () => {
  assert.deepEqual(await startPage('?theme=archipelago', { missingStylesheet: true }), {
    theme: 'islands', panel: 'default', imports: archipelagoImports, sheets: [],
  });
});
