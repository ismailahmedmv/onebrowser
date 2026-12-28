import fs from 'fs';
import { webkit, devices } from 'playwright';
const cur = fs.readFileSync('tools/pagescripts/cookie-banners.js', 'utf8');
const hook = `(()=>{window.__sh=[];const a=Element.prototype.attachShadow;Element.prototype.attachShadow=function(o){const r=a.call(this,o);window.__sh.push([this.localName+'#'+this.id+'.'+this.className,o.mode,r]);return r}})();`;
const look = () => {
  const d = (el) => { const s = getComputedStyle(el), r = el.getBoundingClientRect(); return `${el.localName}#${el.id}.${el.getAttribute('class')} style="${(el.getAttribute('style') || '').slice(0, 200)}" [${s.display},${s.visibility},${s.position},op${s.opacity}] ${Math.round(r.x)},${Math.round(r.y)},${Math.round(r.width)}x${Math.round(r.height)} text=${JSON.stringify((el.innerText || '').slice(0, 160))}`; };
  const out = ['BODY ' + document.body.innerText.length + ' says ' + /Denying consent/.test(document.documentElement.outerHTML)];
  for (const el of document.querySelectorAll('[id*="iubenda-cs"],[class*="iubenda-cs"]')) out.push('IUB ' + d(el));
  for (const el of document.querySelectorAll('body *')) if (/fixed/.test(getComputedStyle(el).position)) out.push('FIX ' + d(el));
  const deep = (root, w) => { const h = (root.innerHTML || '').match(/.{300}(Denying consent|withdraw your consent).{900}/s); if (h) out.push('HTML ' + w + ' ' + h[0]); };
  const bt = (root, w) => { for (const el of root.querySelectorAll('*')) { if (el.localName === 'button' && w) out.push('BTN ' + w + ' ' + el.outerHTML.slice(0, 200) + ' seen=' + (el.getClientRects().length > 0)); if (el.shadowRoot) bt(el.shadowRoot, w + '>' + el.localName); } };
  for (const h of document.querySelectorAll('tb-banner-wrapper')) { out.push('HOST ' + d(h) + ' parent ' + h.parentElement.localName); if (h.shadowRoot) bt(h.shadowRoot, 'tb'); }
  out.push('STATE bodyOverflow=' + getComputedStyle(document.body).overflowY + ' hosts=' + document.querySelectorAll('tb-banner-wrapper').length + ' cookies=' + document.cookie.split('; ').map((c) => c.slice(0, 90)).filter((c) => /iub|consent|euconsent/i.test(c)).join(' ; '));
  deep(document.documentElement, 'page');
  for (const [w, m, r] of window.__sh) { out.push(`SHADOW ${w} ${m} ${r.innerHTML.length} ${JSON.stringify((r.textContent || '').slice(0, 120))}`); deep(r, w); }
  out.push('SCRIPTS ' + [...document.scripts].map((s) => s.src).filter((s) => /iubenda|consent|cookie/i.test(s)).join(' '));
  return out;
};
const b = await webkit.launch();
for (const [name, script, bypassCSP, ms] of [['none', '', false, 25000], ['new', cur, false, 25000]]) {
  const c = await b.newContext({ ...devices['iPhone 15 Pro'], bypassCSP });
  const p = await c.newPage();
  p.on('console', (m) => { if (m.type() === 'error') console.log('console', m.text().slice(0, 200)); });
  await p.addInitScript(hook + script);
  await p.goto('https://www.iubenda.com/en/', { waitUntil: 'domcontentloaded', timeout: 40000 });
  await p.waitForTimeout(ms);
  console.log('###', name, p.url());
  for (const f of p.frames()) { console.log('FRAME', f.url().slice(0, 150)); for (const l of (await f.evaluate(look).catch((e) => [e.message])).slice(0, 60)) console.log(l.slice(0, 1800)); }
  await c.close();
}
await b.close();
