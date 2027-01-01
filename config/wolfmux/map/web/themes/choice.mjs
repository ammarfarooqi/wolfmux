// Which theme the page starts with, and what an own theme changes about its base.
// The few lines in main.js that use this are the only hook into the shared page.
import { BASES, loadSaved } from './custom.mjs';

const DEFAULT_BASE = 'archipelago';
const appHandler = (window) => window.webkit?.messageHandlers?.mapTheme;

/**
 * The browser keeps the choice in its own storage. The Mac app's page keeps nothing on disk,
 * so there the app holds it and the page asks for it.
 */
export async function storeFor(window) {
  const app = appHandler(window);
  if (!app) {
    return {
      getItem: (key) => window.localStorage.getItem(key),
      setItem: (key, value) => window.localStorage.setItem(key, value),
    };
  }
  let held = null;
  try {
    const answer = await app.postMessage({ do: 'load' });
    if (typeof answer === 'string') held = answer;
  } catch {
    // The page starts with the default theme.
  }
  const store = {
    saved: null,
    getItem: () => held,
    setItem(_key, value) {
      held = value;
      store.saved = Promise.resolve(app.postMessage({ do: 'save', text: value }))
        .then((answer) => answer === 'saved', () => false);
    },
  };
  return store;
}

export async function loadChoice(options, window) {
  const store = await storeFor(window);
  const { choice, custom, broken } = loadSaved(store);
  const named = BASES.includes(options.get('theme')) ? options.get('theme') : null;
  const current = named ?? choice ?? DEFAULT_BASE;
  const own = current === 'custom' ? custom : null;
  return { store, current, custom, own, broken, base: own ? own.base : current };
}

export function ownLook(look, own) {
  if (!own) return look;
  const changed = { ...look, still: !own.motion };
  if (look.createWorld) {
    changed.createWorld = (snapshot, options) =>
      look.createWorld(snapshot, { ...options, scenery: own.scenery, sea: own.colors.sea });
  } else if (own.colors.sea && look.background) {
    changed.background = () => own.colors.sea;
  }
  return changed;
}

const PANEL_NAMES = {
  panel: ['--map-ui-surface'], text: ['--map-ui-foreground'], muted: ['--map-ui-muted'],
  accent: ['--map-ui-accent'], danger: ['--map-ui-danger'], sea: ['--map-ui-background'], warn: [],
};

async function addStyle(document, name) {
  const link = document.createElement('link');
  link.rel = 'stylesheet';
  link.href = new URL(name, import.meta.url).href;
  document.head.append(link);
}

/** Colours, motion and the style sheets the choice needs. */
export function dressPage(document, { base, own }) {
  if (base === 'minimal') addStyle(document, './minimal.css');
  if (!own) return;
  addStyle(document, './own.css');
  const root = document.documentElement;
  if (!own.motion) root.setAttribute('data-map-motion', 'off');
  for (const [key, color] of Object.entries(own.colors)) {
    root.setAttribute('data-own-' + key, '');
    root.style.setProperty('--own-' + key, color);
    for (const name of PANEL_NAMES[key]) root.style.setProperty(name, color);
  }
}

/** Puts the Theme button in the panel. Skipped where there is no real page, as in the tests. */
export async function addPicker(panelHost, page, mountButton) {
  const header = panelHost.querySelector?.(mountButton ? ':scope > :is(.wm-ui, .bay-ui)' : '.bay-controls, .wm-controls');
  if (!header || !page.window.document?.createDocumentFragment) return;
  addStyle(page.window.document, './picker.css');
  const { createPicker } = await import('./picker.mjs');
  const { element, button, dialog } = createPicker(page);
  if (mountButton) {
    header.append(dialog);
    mountButton(button);
  } else header.append(element);
}
