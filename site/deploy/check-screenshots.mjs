import { features } from '../features.mjs';
import { screenshots } from '../lib/screenshots.mjs';

if ('WOLFMUX_ROUGH_DIR' in process.env) {
  console.error('Cannot publish a rough preview. Unset WOLFMUX_ROUGH_DIR and rebuild.');
  process.exitCode = 1;
} else {
  const { missing, invalid } = screenshots(features);
  if (missing.length) {
    console.error('Cannot publish. Missing final files in site/screenshots/ — ' + missing.join(', '));
  }
  if (invalid.length) {
    console.error('Cannot publish. Invalid final files in site/screenshots/\n' + invalid.join('\n'));
  }
  if (missing.length || invalid.length) process.exitCode = 1;
}
