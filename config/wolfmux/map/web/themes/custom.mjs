// A theme is data only. Everything that comes from a file or from storage goes through
// parseTheme, which accepts the listed fields and nothing else.

export const SAVE_KEY = 'wolfmux-map-theme';
export const MAX_FILE_BYTES = 64 * 1024;
export const BASES = ['archipelago', 'islands', 'placeholder', 'minimal'];
export const BASE_LABELS = {
  archipelago: 'Archipelago', islands: 'Islands', placeholder: 'Blocks', minimal: 'Minimal',
};
export const COLOR_LABELS = {
  panel: 'Panel background', text: 'Text', muted: 'Quiet text', accent: 'Accent',
  warn: 'Warning', danger: 'Danger', sea: 'Map background',
};
export const SCENERY_LABELS = ['None', 'Less', 'Full'];

const LIGHT = {
  panel: '#ededed', text: '#242424', muted: '#555555', accent: '#235b70', warn: '#7a5200',
  danger: '#9b312c', sea: '#f5f5f5',
};
const BASE_COLORS = {
  archipelago: {
    panel: '#0a2235', text: '#fafffd', muted: '#bad0db', accent: '#75f5c2', warn: '#ffd16b',
    danger: '#ff8969', sea: '#067ca2',
  },
  islands: { ...LIGHT, sea: '#bfd9e8' },
  placeholder: LIGHT,
  minimal: LIGHT,
};
const MAX_NAMES = 100;
const BANNED_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
// The Archipelago draws some alerts and marks in these colours whatever the theme says.
const FIXED_ALERTS = ['#ff8969', '#ffd16b'];
// These carry words and alerts: a theme in which they cannot be read is refused.
const MUST_READ = ['text', 'warn', 'danger'];
const FIELDS = ['format', 'version', 'name', 'base', 'colors', 'scenery', 'motion', 'names'];
const COLOR = /^#[0-9a-f]{6}$/;
// No addresses, markup or paths, and no invisible or direction-changing characters.
const REFUSED = /[<>\\/@]|[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]|www\.|\b(?:https?|ftp|file|data|javascript|mailto):|[a-z0-9-]\.(?:com|net|org|io|dev|app|ai|co|sh)\b/iu;

const isRecord = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const isName = (value, limit) => typeof value === 'string' && value.trim().length > 0 &&
  value.length <= limit && !REFUSED.test(value);

export function defaultTheme(base) {
  return {
    format: 'wolfmux-map-theme', version: 1, name: 'My theme', base, colors: {},
    scenery: 2, motion: true, names: {},
  };
}

function problemIn(value) {
  if (!isRecord(value)) return 'This is not a theme file.';
  const keys = Object.keys(value);
  if (keys.length !== FIELDS.length || !FIELDS.every((key) => keys.includes(key))) {
    return 'The file has missing or unknown fields.';
  }
  if (value.format !== 'wolfmux-map-theme' || value.version !== 1) return 'This is not a Wolfmux theme of version 1.';
  if (!isName(value.name, 40)) return 'The theme name is not allowed.';
  if (!BASES.includes(value.base)) return 'The base theme is not known.';
  if (!isRecord(value.colors) || !Object.entries(value.colors).every(([key, color]) =>
    Object.hasOwn(COLOR_LABELS, key) && typeof color === 'string' && COLOR.test(color))) {
    return 'Colours must be six-digit codes like #1a2b3c.';
  }
  if (![0, 1, 2].includes(value.scenery)) return 'Scenery must be 0, 1 or 2.';
  if (typeof value.motion !== 'boolean') return 'Motion must be true or false.';
  const colors = effectiveColors(value);
  if (MUST_READ.some((key) => contrastRatio(colors[key], colors.panel) < 4.5) ||
      (value.base !== 'archipelago' && contrastRatio(colors.text, colors.sea) < 4.5)) {
    return 'Text, warning and danger must be easy to read (4.5 to 1) on their backgrounds.';
  }
  if (value.base === 'archipelago' && value.colors.panel &&
      FIXED_ALERTS.some((alert) => contrastRatio(alert, colors.panel) < 4.5)) {
    return 'The panel background must stay dark enough for the fixed alert colours.';
  }
  if (!isRecord(value.names)) return 'Area names are not readable.';
  const names = Object.entries(value.names);
  if (names.length > MAX_NAMES || !names.every(([team, alias]) =>
    !BANNED_KEYS.has(team) && isName(team, 64) && isName(alias, 40))) {
    return 'An area name is not allowed.';
  }
  return '';
}

/** JSON.parse keeps the last of two equal keys without a word, so they are looked for first. */
function hasDoubleKey(source) {
  const open = [];
  for (const [token, after] of source.matchAll(/"(?:[^"\\]|\\.)*"(\s*:)?|[{}]/g)) {
    if (token === '{') open.push(new Set());
    else if (token === '}') open.pop();
    else if (token.endsWith(':')) {
      const key = JSON.parse(token.slice(0, token.lastIndexOf('"') + 1));
      if (open.at(-1)?.has(key)) return true;
      open.at(-1)?.add(key);
    }
  }
  return false;
}

export function parseTheme(source) {
  if (typeof source !== 'string' || new TextEncoder().encode(source).length > MAX_FILE_BYTES) {
    return { error: 'The file is too large.' };
  }
  let value;
  try {
    value = JSON.parse(source);
    if (hasDoubleKey(source)) return { error: 'The file names a field twice.' };
  } catch {
    return { error: 'This is not a theme file.' };
  }
  const error = problemIn(value);
  return error ? { error } : { theme: value };
}

/** What goes into a file: no team or project names, so area names stay on this Mac. */
export function exportTheme(theme) {
  return JSON.stringify({ ...theme, names: {} }, null, 2) + '\n';
}

export function serialTheme(theme) {
  return JSON.stringify(theme, null, 2) + '\n';
}

export function effectiveColors(theme) {
  return { ...BASE_COLORS[theme.base], ...theme.colors };
}

function luminance(color) {
  const [red, green, blue] = [1, 3, 5].map((at) => {
    const channel = Number.parseInt(color.slice(at, at + 2), 16) / 255;
    return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * red + 0.7152 * green + 0.0722 * blue;
}

export function contrastRatio(first, second) {
  const [low, high] = [luminance(first), luminance(second)].sort((a, b) => a - b);
  return (high + 0.05) / (low + 0.05);
}

export function contrastProblems(theme) {
  const colors = effectiveColors(theme);
  return [['text', 4.5], ['muted', 4.5], ['accent', 3], ['warn', 3], ['danger', 3]]
    .map(([key, least]) => ({ key, least, ratio: contrastRatio(colors[key], colors.panel) }))
    .filter(({ ratio, least }) => ratio < least)
    .map(({ key, least, ratio }) =>
      `${COLOR_LABELS[key]} is hard to read on the panel background: ${ratio.toFixed(1)} to 1, needs ${least}.`);
}

export function loadSaved(store) {
  const nothing = { choice: null, custom: null };
  let text;
  try {
    text = store.getItem(SAVE_KEY);
  } catch {
    return nothing;
  }
  if (text == null) return nothing;
  try {
    const value = JSON.parse(text);
    const custom = value.custom && !problemIn(value.custom) ? value.custom : null;
    const known = BASES.includes(value.choice) || (value.choice === 'custom' && custom);
    const result = { choice: known ? value.choice : null, custom };
    return (value.custom && !custom) || (value.choice && !known) ? { ...result, broken: true } : result;
  } catch {
    return { ...nothing, broken: true };
  }
}

export function saveSaved(store, { choice, custom }) {
  try {
    store.setItem(SAVE_KEY, JSON.stringify({ choice, custom }));
    return true;
  } catch {
    return false;
  }
}

/** Own names of areas are for the scene. Lists, commands and ids keep the real names. */
export function renameSnapshot(snapshot, names) {
  if (!Object.keys(names).length) return snapshot;
  return {
    ...snapshot,
    projects: snapshot.projects.map((project) => ({
      ...project,
      teams: project.teams.map((team) => Object.hasOwn(names, team.name)
        ? { ...team, name: names[team.name] } : team),
    })),
  };
}
