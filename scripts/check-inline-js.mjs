import { readFileSync } from 'node:fs';
import { Script } from 'node:vm';

const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const scriptPattern = /<script\\b([^>]*)>([\\s\\S]*?)<\\/script>/gi;
let count = 0;
let match;

while ((match = scriptPattern.exec(html)) !== null) {
  const attributes = match[1].trim();
  if (/\\bsrc\\s*=/.test(attributes)) continue;

  count += 1;
  try {
    new Script(match[2], { filename: 'index.html:inline-script-' + count });
  } catch (error) {
    console.error('JavaScript syntax error in inline script #' + count + ':');
    console.error(error.message);
    process.exitCode = 1;
  }
}

if (count === 0) {
  console.error('No inline JavaScript blocks were found in index.html.');
  process.exitCode = 1;
} else if (process.exitCode !== 1) {
  console.log('JavaScript syntax check passed (' + count + ' inline script block).');
}
