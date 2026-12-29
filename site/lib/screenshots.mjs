import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const finalDir = fileURLToPath(new URL('../screenshots/', import.meta.url));
const pngSignature = Buffer.from('89504e470d0a1a0a', 'hex');
export const screenshotSizes = {
  desktop: { width: 2880, height: 1800 },
  phone: { width: 1170, height: 2532 },
};
const slots = {
  agent: {
    title: 'Live screen',
    alt: 'Pip’s terminal shows the gift-wrap checkout tests beside the Studio island.',
    phone: true,
    width: 1008,
  },
  overview: {
    title: 'Team map',
    alt: 'The Studio, Dispatch and Stockroom teams on separate islands on the map.',
    phone: true,
    width: 728,
  },
  'mac-app': { title: 'Wolfmux for Mac', alt: 'The team map in a Wolfmux window on macOS.' },
  settings: { title: 'Settings', alt: 'The Wolfmux Settings window with configuration options for the Mac app.' },
};

export function screenshotVariants(stem) {
  const phone = stem.endsWith('-phone');
  const original = screenshotSizes[phone ? 'phone' : 'desktop'];
  const width = phone ? 390 : slots[stem].width ?? 728;
  const height = Math.round(width * original.height / original.width);
  return {
    width,
    height,
    avif: [`${stem}.avif`, `${stem}@2x.avif`],
    webp: [`${stem}.webp`, `${stem}@2x.webp`],
  };
}

export function visibleSlots(flags) {
  const names = [];
  if (flags.map) {
    if (flags.liveScreen) names.push('agent');
    names.push('overview');
  }
  if (flags.macApp) names.push(flags.settings ? 'settings' : 'mac-app');
  return names;
}

function pngProblem(source, { width, height }) {
  // Signature (8 bytes) and the complete IHDR chunk (25 bytes).
  const header = Buffer.alloc(33);
  const fd = fs.openSync(source, 'r');
  let bytesRead;
  try {
    bytesRead = fs.readSync(fd, header);
  } finally {
    fs.closeSync(fd);
  }
  const signatureBytes = Math.min(bytesRead, pngSignature.length);
  if (!header.subarray(0, signatureBytes).equals(pngSignature.subarray(0, signatureBytes))) {
    return 'invalid PNG signature';
  }
  if (bytesRead < header.length) return 'truncated PNG header';
  if (header.readUInt32BE(8) !== 13 || header.toString('latin1', 12, 16) !== 'IHDR') {
    return 'invalid PNG IHDR chunk';
  }
  const actualWidth = header.readUInt32BE(16);
  const actualHeight = header.readUInt32BE(20);
  if (actualWidth !== width || actualHeight !== height) {
    return `PNG measures ${actualWidth}x${actualHeight}`;
  }
}

// Publication and local builds use the same list. Rough input is never
// searched for final files or copied wholesale into the output.
export function screenshots(flags, { directory = finalDir, rough, requireVariants = false } = {}) {
  const missing = [];
  const invalid = [];
  const files = {};
  const resolve = (name, variants, phone = false) => {
    const stem = name + (phone ? '-phone' : '');
    const filename = stem + '.png';
    const source = path.join(directory, filename);
    const stat = fs.statSync(source, { throwIfNoEntry: false });
    if (stat?.isFile()) {
      const expected = screenshotSizes[phone ? 'phone' : 'desktop'];
      const problem = pngProblem(source, expected);
      if (problem) {
        invalid.push(`${filename} — ${problem}, expected a ${expected.width}x${expected.height} PNG`);
        return null;
      }
      const encoded = screenshotVariants(stem);
      const sources = [...encoded.avif, ...encoded.webp].map((file) => [file, path.join(directory, file)]);
      const missingVariants = sources.filter(([, file]) => {
        const variant = fs.statSync(file, { throwIfNoEntry: false });
        return !variant?.isFile() || variant.size === 0;
      });
      if (!missingVariants.length) {
        variants[filename] = encoded;
        for (const [file, variant] of sources) files[file] = variant;
      } else if (requireVariants) {
        invalid.push(`${filename} is missing ${missingVariants.map(([file]) => file).join(', ')}. Run node site/deploy/prepare-screenshots.mjs <source-folder> from the repository root.`);
        return null;
      } else {
        files[filename] = source;
      }
      return filename;
    }
    missing.push(filename);
    if (rough && !phone && slots[name].phone) {
      const preview = path.join(rough, name + '-light.png');
      if (fs.existsSync(preview)) {
        files[filename] = preview;
        return filename;
      }
    }
    return null;
  };
  const pictures = {};
  for (const name of visibleSlots(flags)) {
    const variants = {};
    const desktop = resolve(name, variants);
    const phone = slots[name].phone ? resolve(name, variants, true) : null;
    pictures[name] = { desktop, phone, portrait: Boolean(slots[name].phone && (!rough || phone)), variants };
  }
  return { pictures, files, missing, invalid };
}

export function frame(base, name, pictures, eager = false) {
  const { alt, title } = slots[name];
  const { desktop, phone, portrait, variants = {} } = pictures[name];
  const url = (file) => `${base}/assets/screenshots/${file}`;
  const empty = (size) => `<div class="shot empty ${size}">
    <strong>${title}</strong><span>Screenshot to come</span></div>`;
  const link = (file, size) => `<a class="${size}" href="${url(variants[file]?.webp[1] ?? file)}" aria-label="Open full size — ${alt}"></a>`;
  // Native links let keyboard and touch users open the larger capture
  // even with scripting disabled. Only the matching source is downloaded.
  const image = desktop || phone;
  const both = desktop && phone;
  const size = !portrait || both ? '' : desktop ? 'desktop' : 'phone';
  const phoneMedia = ' media="(max-width: 36rem)"';
  const phoneSize = variants[phone] ?? screenshotSizes.phone;
  const imageVariants = variants[image];
  const imageSize = imageVariants ?? (desktop ? screenshotSizes.desktop : phoneSize);
  const dimensions = ({ width, height }) => `width="${width}" height="${height}"`;
  const srcset = ([one, two]) => `${url(one)} 1x, ${url(two)} 2x`;
  const source = (variant, type, media = '') =>
    `<source${media} type="image/${type}" srcset="${srcset(variant[type])}" ${dimensions(variant)}>`;
  let phoneSources = '';
  if (both) {
    phoneSources = variants[phone]
      ? source(phoneSize, 'avif', phoneMedia) + source(phoneSize, 'webp', phoneMedia)
      : `<source${phoneMedia} srcset="${url(phone)}" ${dimensions(phoneSize)}>`;
  }
  const shot = image ? `<div class="shot ${size} ${portrait ? 'portrait' : ''}">
    <picture>
      ${phoneSources}
      ${imageVariants ? source(imageVariants, 'avif') : ''}
      <img src="${url(imageVariants?.webp[0] ?? image)}"${imageVariants ? ` srcset="${srcset(imageVariants.webp)}"` : ''} ${dimensions(imageSize)}
        alt="${alt}" ${eager ? 'loading="eager" fetchpriority="high"' : 'loading="lazy"'} decoding="async">
    </picture>
    ${desktop ? link(desktop, both ? 'desktop' : '') : ''}${phone ? link(phone, both ? 'phone' : '') : ''}
  </div>` : '';
  const placeholder = !image ? empty('') : size ? empty(desktop ? 'phone' : 'desktop') : '';
  return `<div class="frame" data-slot="${name}">${shot}${placeholder}</div>`;
}
