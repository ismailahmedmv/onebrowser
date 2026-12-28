// Tries the cookie pop-up script on real websites, in the engines of Safari and
// Chrome: a pop-up that shows without the script must be gone with it.
//   node tools/pagescripts/real_sites.mjs
// Checks runs it when asked to (.github/workflows/checks.yml, "real_sites"). A site
// that shows no pop-up today, or doesn't open, says nothing either way.
import fs from 'fs';
import { playwright } from '../playwright.mjs';

const script = fs.readFileSync(new URL('cookie-banners.js', import.meta.url), 'utf8');
// Each uses another consent tool; most are the tool's own site.
const sites = [
  ['https://www.iubenda.com/en/', 'tb-banner-wrapper, #iubenda-cs-banner'],
  ['https://www.cookiebot.com/en/', '#CybotCookiebotDialog'],
  ['https://www.onetrust.com/', '#onetrust-banner-sdk'],
  ['https://usercentrics.com/', '#usercentrics-root, #usercentrics-cmp-ui, #CybotCookiebotDialog'],
  ['https://www.didomi.io/', '#didomi-host'],
  ['https://www.cookieyes.com/', '.cky-consent-container'],
  ['https://complianz.io/', '.cmplz-cookiebanner'],
  ['https://www.osano.com/', '.osano-cm-window'],
];

// Whether anything of the pop-up can be seen, also inside shadow roots.
const seen = (selector) => {
  const shows = (el) => {
    const box = el.getBoundingClientRect(), style = getComputedStyle(el);
    if (style.display === 'none') return false;
    const self = box.width > 40 && box.height > 15 && box.bottom > 0 && box.top < innerHeight &&
      style.visibility !== 'hidden' && style.opacity !== '0' && (el.innerText || '').trim() !== '';
    return self || [...el.children, ...(el.shadowRoot ? el.shadowRoot.children : [])].some(shows);
  };
  return [...document.querySelectorAll(selector)].some(shows);
};

async function look(browser, device, url, selector, withScript) {
  const context = await browser.newContext(device);
  try {
    const page = await context.newPage();
    if (withScript) await page.addInitScript(script);
    await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 40000 });
    // The script stops looking after 10 seconds.
    if (withScript) await page.waitForTimeout(13000);
    else await page.waitForFunction(seen, selector, { timeout: 13000 }).catch(() => {});
    return await page.evaluate(seen, selector);
  } finally {
    await context.close();
  }
}

let failed = 0, tried = 0;
await Promise.all([['webkit', 'iPhone 15 Pro'], ['chromium', 'Pixel 7']].map(async ([engine, device]) => {
  const browser = await playwright[engine].launch();
  for (const [url, selector] of sites) {
    const name = `${engine}: ${new URL(url).host}`;
    try {
      if (!await look(browser, playwright.devices[device], url, selector, false)) {
        console.log(`skip ${name} shows no pop-up here today`);
        continue;
      }
      const stays = await look(browser, playwright.devices[device], url, selector, true);
      tried++;
      if (stays) failed++;
      console.log(stays ? `FAIL ${name}: the pop-up stays` : `ok   ${name}: the pop-up is gone`);
    } catch (e) {
      console.log(`skip ${name} didn't open: ${e.message.split('\n')[0]}`);
    }
  }
  await browser.close();
}));
if (!tried) console.log('FAIL no site showed a pop-up, so nothing was checked');
process.exit(failed || !tried ? 1 : 0);
