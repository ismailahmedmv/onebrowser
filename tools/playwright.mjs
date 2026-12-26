// Finds Playwright for the page-script checks, wherever it's installed: in the
// repo, on NODE_PATH, or globally (npm install -g playwright), which Node
// doesn't look at by itself.
import { execFileSync } from 'child_process';
import { createRequire } from 'module';
import path from 'path';

function load() {
  try { return createRequire(import.meta.url)('playwright'); } catch (e) {}
  try {
    const root = execFileSync('npm', ['root', '-g'], { encoding: 'utf8' }).trim();
    return createRequire(path.join(root, '/'))('playwright');
  } catch (e) {}
  console.error('Playwright isn\'t installed: npm install -g playwright && playwright install chromium');
  process.exit(1);
}

export const playwright = load();
