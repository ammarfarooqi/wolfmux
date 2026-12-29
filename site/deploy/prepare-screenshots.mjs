import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { screenshotSizes, screenshotVariants } from '../lib/screenshots.mjs';

const captures = ['agent', 'agent-phone', 'overview', 'overview-phone', 'mac-app'];
const output = fileURLToPath(new URL('../screenshots/', import.meta.url));
const preview = fileURLToPath(new URL('../.preview/', import.meta.url));

async function prepare(sourceDirectory) {
  await fs.mkdir(output, { recursive: true });
  await fs.mkdir(preview, { recursive: true });
  const staging = await fs.mkdtemp(path.join(preview, 'convert-screenshots-'));
  try {
    for (const stem of captures) {
      const sourceName = stem + '.png';
      const source = path.join(sourceDirectory, sourceName);
      const actual = await sharp(source).metadata();
      const expected = screenshotSizes[stem.endsWith('-phone') ? 'phone' : 'desktop'];
      if (actual.format !== 'png' || actual.width !== expected.width || actual.height !== expected.height) {
        throw new Error(sourceName + ' is ' + actual.format + ' at ' + actual.width + 'x' + actual.height +
          ', expected PNG at ' + expected.width + 'x' + expected.height + '.');
      }

      const variants = screenshotVariants(stem);
      for (const density of [1, 2]) {
        const scaled = sharp(source).resize(variants.width * density, variants.height * density, { fit: 'fill' });
        await scaled.clone().avif({ quality: 56, effort: 5, chromaSubsampling: '4:4:4' })
          .toFile(path.join(staging, variants.avif[density - 1]));
        await scaled.webp({ quality: 84, effort: 5 })
          .toFile(path.join(staging, variants.webp[density - 1]));
      }
      await fs.copyFile(source, path.join(staging, sourceName));
    }

    // Validate and encode the whole set before replacing any existing files.
    for (const file of await fs.readdir(staging)) {
      await fs.rename(path.join(staging, file), path.join(output, file));
    }
  } finally {
    await fs.rm(staging, { recursive: true, force: true });
  }
}

try {
  if (process.argv.length !== 3) throw new Error('Run node site/deploy/prepare-screenshots.mjs <source-folder>.');
  await prepare(path.resolve(process.argv[2]));
  console.log('Prepared 1x and 2x AVIF and WebP variants for all five screenshots.');
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
