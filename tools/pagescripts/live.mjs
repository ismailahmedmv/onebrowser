// Looks at real cookie pop-ups in WebKit with and without the script.
import fs from 'fs';
import { webkit, devices } from 'playwright';
const cur = fs.readFileSync('tools/pagescripts/cookie-banners.js', 'utf8');
const old = fs.readFileSync('tools/pagescripts/old-cookie.txt', 'utf8');
const log = `window.__clicks=[];document.addEventListener('click',e=>{const t=e.composedPath()[0];window.__clicks.push([Math.round(performance.now()),e.isTrusted,t.id,String(t.className),(t.textContent||'').trim().slice(0,30)])},true);`;
const find = () => {
  const out = [];
  const walk = (root, where) => {
    for (const el of root.querySelectorAll('*')) {
      if (el.shadowRoot) walk(el.shadowRoot, where + ' >shadow of ' + el.localName + '#' + el.id);
      if (!/^(BUTTON|A|INPUT)$/.test(el.tagName) && el.getAttribute('role') !== 'button') continue;
      const t = (el.innerText || el.value || '').trim();
      if (!/^(reject|decline|deny|refuse|accept|allow|necessary|only)/i.test(t) || t.length > 50) continue;
      const up = []; let p = el;
      for (let i = 0; p && i < 7; i++, p = p.parentElement) { const s = getComputedStyle(p); up.push(`${p.localName}#${p.id}.${String(p.className && p.className.baseVal === undefined ? p.className : '').slice(0, 60)}[${s.display},${s.visibility},op${s.opacity}]`); }
      out.push({ where, t, seen: el.getClientRects().length > 0, style: (el.parentElement.getAttribute('style') || '').slice(0, 100), up });
    }
  };
  walk(document, 'page');
  return { out, clicks: window.__clicks };
};
const b = await webkit.launch();
for (const url of ['https://www.iubenda.com/en/', 'https://stackoverflow.com/', 'https://www.cookiebot.com/en/', 'https://www.onetrust.com/', 'https://www.osano.com/', 'https://www.cookieyes.com/', 'https://usercentrics.com/', 'https://www.didomi.io/']) {
  for (const [name, script] of [['none', ''], ['old', old], ['new', cur]]) {
    const c = await b.newContext({ ...devices['iPhone 15 Pro'], bypassCSP: true });
    const p = await c.newPage();
    p.on('pageerror', (e) => { if (/cookie-banner|_rejectButton/.test(e.stack || '')) console.log('ERR', e.message); });
    await p.addInitScript(log + script);
    try {
      await p.goto(url, { waitUntil: 'domcontentloaded', timeout: 40000 });
      await p.waitForTimeout(14000);
      console.log(`### ${url} ${name}`);
      for (const f of p.frames()) {
        const r = await f.evaluate(find).catch((e) => ({ out: [], err: e.message.slice(0, 80) }));
        if (r.out.length || (r.clicks && r.clicks.length)) console.log(f === p.mainFrame() ? 'main' : 'frame ' + f.url().slice(0, 80), JSON.stringify(r.clicks), '\n' + r.out.slice(0, name === 'none' ? 6 : 4).map((o) => JSON.stringify(o)).join('\n'));
      }
    } catch (e) { console.log(`### ${url} ${name} ${e.message.split('\n')[0]}`); }
    await c.close();
  }
}
await b.close();
