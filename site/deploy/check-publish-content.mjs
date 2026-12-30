import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const textFiles = /\.(?:html?|xml|json|txt|css|m?js|svg|webmanifest|md)$/i;
const unfinished = /\b(?:vNEXT|DATE|DRAFT)\b|<!--\s*draft\b|\[\[?draft\b|\bdraft:\s*true\b/;

function check(directory) {
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const file = path.join(directory, entry.name);
    if (entry.isDirectory()) {
      check(file);
    } else if (entry.isFile() && textFiles.test(entry.name)) {
      const marker = fs.readFileSync(file, 'utf8').match(unfinished);
      if (marker) {
        console.error('Cannot publish: ' + path.relative(dist, file) + ' contains ' + marker[0] + '.');
        process.exitCode = 1;
      }
    }
  }
}

check(dist);
