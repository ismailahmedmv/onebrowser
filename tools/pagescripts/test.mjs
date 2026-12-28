// Checks the page scripts in Chromium: cookie pop-ups get "reject" pressed and
// other questions don't, fingerprint noise is steady per site and session and
// breaks nothing, video players start without their ad script, and YouTube's ad
// data is removed. It can't check Safari's engine or the real youtube.com.
//   node tools/pagescripts/test.mjs
import fs from 'fs';
import path from 'path';
import { playwright } from '../playwright.mjs';

const dir = path.dirname(new URL(import.meta.url).pathname);
const read = (name) => fs.readFileSync(path.join(dir, name), 'utf8');
const browser = await playwright.chromium.launch();
let failed = 0;
const check = (ok, what) => { console.log((ok ? 'ok   ' : 'FAIL ') + what); if (!ok) failed++; };

// Opens html at https://host/path with the scripts in it. "others" answers
// requests to other addresses: URL part -> how; anything else is blocked.
async function page(html, scripts, host = 'example.test', { path: at = '', others = {} } = {}) {
  const p = await browser.newPage();
  const errors = [];
  p.on('pageerror', (e) => errors.push(e.message));
  for (const s of scripts) await p.addInitScript(s);
  await p.route('**/*', (r) => {
    const url = r.request().url();
    const key = Object.keys(others).find((k) => url.includes(k));
    return key ? r.fulfill(others[key]) : r.abort();
  });
  await p.route(`https://${host}/**`, (r) => r.fulfill({ contentType: 'text/html', body: html }));
  await p.goto(`https://${host}/${at}`);
  return { p, errors };
}

// Cookie pop-ups.
{
  const html = `<body><div id="onetrust-consent-sdk"><button id="onetrust-accept-btn-handler" onclick="window.r='accept'">Accept</button>
    <button id="onetrust-reject-all-handler" onclick="window.r='reject'">Reject All</button></div></body>`;
  const { p, errors } = await page(html, [read('cookie-banners.js')]);
  await p.waitForTimeout(300);
  check(await p.evaluate(() => window.r) === 'reject', 'OneTrust: Reject All clicked');
  check(errors.length === 0, 'cookie script: no page errors');
  await p.close();
}
{
  const html = `<body><p><button onclick="window.other=1">Reject</button></p>
    <div class="my-cookie-notice"><button onclick="window.r='accept'">Accept all</button><button onclick="window.r='reject'">Alle ablehnen</button></div></body>`;
  const { p } = await page(html, [read('cookie-banners.js')]);
  await p.waitForTimeout(300);
  check(await p.evaluate(() => window.r) === 'reject', 'unknown tool: reject button in a cookie box clicked');
  check(await p.evaluate(() => window.other) === undefined, 'buttons outside cookie boxes left alone');
  await p.close();
}
{
  const html = `<body><div id="CybotCookiebotDialog">Cookies <button>OK</button></div></body>`;
  const { p } = await page(html, [read('cookie-banners.js')]);
  await p.waitForTimeout(2800);
  check(await p.evaluate(() => getComputedStyle(document.getElementById('CybotCookiebotDialog')).display) === 'none',
    'banner with nothing to reject is hidden');
  await p.close();
}

{
  // The button is in the page before the tool's own script listens to it.
  const html = `<body><div id="iubenda-cs-banner">We use cookies <button class="iubenda-cs-reject-btn">Reject</button></div>
    <script>setTimeout(() => { document.querySelector('button').onclick = () => { window.r = 'reject'; document.getElementById('iubenda-cs-banner').remove(); }; }, 700)</script></body>`;
  const { p, errors } = await page(html, [read('cookie-banners.js')]);
  await p.waitForTimeout(2000);
  check(await p.evaluate(() => window.r) === 'reject', 'a press that came too early is repeated');
  await p.evaluate(() => { document.body.innerHTML = '<div id="iubenda-cs-banner">Cookie settings</div>'; });
  await p.waitForTimeout(1500);
  check(await p.evaluate(() => getComputedStyle(document.getElementById('iubenda-cs-banner')).display) === 'block',
    'after an answer, cookie settings can still be opened');
  check(errors.length === 0, 'cookie script: no page errors');
  await p.close();
}
{
  const html = `<body><div id="iubenda-cs-banner">We use cookies <button class="iubenda-cs-reject-btn" onclick="window.n=(window.n||0)+1">Reject</button></div></body>`;
  const { p } = await page(html, [read('cookie-banners.js')]);
  await p.waitForTimeout(4500);
  check(await p.evaluate(() => getComputedStyle(document.getElementById('iubenda-cs-banner')).display) === 'none',
    'a pop-up that ignores the answer is hidden');
  check(await p.evaluate(() => window.n) <= 4, 'and is pressed a few times at most');
  await p.close();
}

// What the cookie script must leave alone, or answer in a harder place.
{
  const answered = async (html, options, wait = 1300) => {
    const { p, errors } = await page(`<body>${html}</body>`, [read('cookie-banners.js')], 'example.test', options);
    await p.waitForTimeout(wait);
    const r = await p.evaluate(() => window.r);
    check(errors.length === 0, 'cookie script: no page errors');
    await p.close();
    return r;
  };
  const buttons = `<button onclick="window.r='deny'">Deny</button><button onclick="window.r='allow'">Allow</button>`;
  const footer = '<footer><a href="/cookies">Cookie policy</a></footer>';
  check(await answered(`<div class="consent-page"><h1>Photo App wants to see your files</h1><form class="consent-form">${buttons}</form>${footer}</div>`)
    === undefined, 'Deny on an account access page left alone');
  check(await answered(`<div role="dialog" class="consent"><p>Photo App wants to see your files. We use cookies to keep you signed in.</p>${buttons}</div>`,
    { path: 'authorize?client_id=1&redirect_uri=x' }) === undefined, 'Deny on an OAuth address left alone, even with cookie wording');
  check(await answered(`<div role="dialog">Ana invites you to her cookie baking group <input type="email">
    <button onclick="window.r='decline'">Decline</button></div>`) === undefined, 'a dialog with something to type left alone');
  check(await answered(`<div role="dialog">Ana is calling <button onclick="window.r='decline'">Decline</button></div>${footer}`)
    === undefined, 'Decline in another dialog left alone');
  check(await answered(`<div style="position:fixed;bottom:0">We use cookies. <a role="button" href="/no" onclick="window.r='left'">Reject</a></div>`)
    === undefined, 'a button that leads to another page left alone');
  check(await answered(`<div style="position:fixed;bottom:0"><p>We use cookies and similar technology.</p>
    <button style="position:fixed;bottom:0" onclick="window.r='reject'">Reject all</button></div>`) === 'reject', 'fixed box without a cookie name: Reject all pressed');
  check(await answered(`<div class="qc-cmp2-container"><div class="qc-cmp2-summary-buttons"><button mode="secondary" onclick="window.r='more'">MORE OPTIONS</button></div></div>`)
    === undefined, 'Quantcast: More options is not taken for reject');
  check(await answered(`<div id="usercentrics-root"></div><script>
    document.getElementById('usercentrics-root').attachShadow({ mode: 'open' }).innerHTML =
      '<button data-testid="uc-deny-all-button" onclick="window.r=\\'reject\\'">Deny</button>'</script>`) === 'reject', 'Usercentrics: reject in its shadow root pressed');
  check(await answered(`<script>setTimeout(() => { document.body.innerHTML = '<div id="onetrust-consent-sdk"><button id="onetrust-reject-all-handler" onclick="window.r=\\'reject\\'">Reject</button></div>' }, 3000)</script>`,
    {}, 3600) === 'reject', 'a known pop-up that comes late is still answered');
}
{
  const count = `(() => { const q = document.querySelectorAll; window.looks = 0;
    document.querySelectorAll = function (s) { if (s.startsWith('button, ')) window.looks++; return q.call(this, s); }; })()`;
  const { p } = await page('<body></body>', [count, read('cookie-banners.js')]);
  const looks = await p.evaluate(async () => {
    window.looks = 0;
    for (let i = 0; i < 100; i++) { document.body.append(document.createElement('p')); await new Promise((r) => setTimeout(r, 10)); }
    return window.looks;
  });
  check(looks >= 2 && looks <= 8, `busy page: looked ${looks} times in about a second, not 100`);
  await p.close();
}

// Fingerprint.
const fp = (seed) => read('fingerprint.js').replaceAll('__ONE_SEED__', String(seed));
const drawAndRead = () => {
  const c = document.createElement('canvas'); c.width = 200; c.height = 50;
  const x = c.getContext('2d'); x.fillStyle = '#f60'; x.fillRect(0, 0, 200, 50);
  x.fillStyle = '#069'; x.font = '14px Arial'; x.fillText('One Browser fingerprint', 2, 20);
  return c.toDataURL();
};
{
  const plain = await page('<body></body>', []);
  const base = await plain.p.evaluate(drawAndRead);
  await plain.p.close();
  const a = await page('<body></body>', [fp(1234)]);
  const a1 = await a.p.evaluate(drawAndRead);
  const a2 = await a.p.evaluate(drawAndRead);
  const b = await page('<body></body>', [fp(99)]);
  const b1 = await b.p.evaluate(drawAndRead);
  const c = await page('<body></body>', [fp(1234)], 'other.test');
  const c1 = await c.p.evaluate(drawAndRead);
  check(a1 !== base, 'canvas read-back changed');
  check(a1 === a2, 'same site and session: same answer');
  check(a1 !== b1, 'new session: different answer');
  check(a1 !== c1, 'other site: different answer');
  check(await a.p.evaluate(() => navigator.hardwareConcurrency) === 4, 'hardwareConcurrency fixed at 4');
  check(await a.p.evaluate(() => HTMLCanvasElement.prototype.toDataURL.toString().includes('[native code]')), 'patched functions look native');
  check(a.errors.length === 0, 'fingerprint script: no page errors');
  check(await a.p.evaluate(() => !Object.getOwnPropertyNames(window).some((n) => /oneBrowser/i.test(n))), 'no trace of the script on window');
  check(await a.p.evaluate(() => {
    const f = CanvasRenderingContext2D.prototype.getImageData, t = Function.prototype.toString;
    const g = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency').get;
    let wrongCall = ''; try { f.call({}); } catch (e) { wrongCall = e.name; }
    return t.call(f) === 'function getImageData() { [native code] }' && t.call(t) === 'function toString() { [native code] }' &&
      g.toString() === 'function get hardwareConcurrency() { [native code] }' && !Object.hasOwn(f, 'toString') &&
      f.name === 'getImageData' && f.length === 4 && wrongCall === 'TypeError';
  }), 'name, length, text and errors of patched functions as before');

  // Things sites rely on that the noise must not break.
  const intact = await a.p.evaluate(async () => {
    const canvas = (w, h) => { const c = document.createElement('canvas'); c.width = w; c.height = h; return [c, c.getContext('2d')]; };
    const same = (x, y) => x.length === y.length && x.every((v, i) => v === y[i]);
    const [, solid] = canvas(100, 100); solid.fillStyle = 'rgb(10,20,30)'; solid.fillRect(0, 0, 100, 100);
    const s = solid.getImageData(0, 0, 100, 100).data;
    const [, clear] = canvas(100, 100);
    const [pc, photo] = canvas(200, 100);
    const g = photo.createLinearGradient(0, 0, 200, 100); g.addColorStop(0, '#123'); g.addColorStop(1, '#fed'); photo.fillStyle = g; photo.fillRect(0, 0, 200, 100);
    const first = photo.getImageData(0, 0, 200, 100);
    const part = photo.getImageData(60, 30, 80, 40);
    let partSame = true;
    for (let y = 0; y < 40; y++) for (let x = 1; x < 79; x++) for (let k = 0; k < 4; k++) {
      if (part.data[(y * 80 + x) * 4 + k] !== first.data[((y + 30) * 200 + x + 60) * 4 + k]) partSame = false;
    }
    const image = new Image(); image.src = pc.toDataURL(); await image.decode();
    const [, saved] = canvas(200, 100); saved.drawImage(image, 0, 0);
    const savedData = saved.getImageData(0, 0, 200, 100).data;
    photo.putImageData(first, 0, 0);
    const again = photo.getImageData(0, 0, 200, 100).data;
    const [, one] = canvas(100, 100); one.fillStyle = 'rgb(100,101,102)'; one.fillRect(5, 5, 1, 1);
    return {
      solid: s.every((v, i) => v === [10, 20, 30, 255][i % 4]),
      clear: clear.getImageData(0, 0, 100, 100).data.every((v) => v === 0),
      partSame, savedSame: same(savedData, first.data), roundTrip: same(again, first.data),
      pick: [...one.getImageData(5, 5, 1, 1).data].join() === '100,101,102,255',
    };
  });
  check(intact.solid && intact.clear, 'one-colour and empty canvases read back exactly');
  check(intact.partSame, 'part of a picture reads like the same part of the whole');
  check(intact.savedSame, 'a saved picture matches what was read');
  check(intact.roundTrip, 'writing back and reading again changes nothing more');
  check(intact.pick, 'reading one pixel is exact');

  const gl = await a.p.evaluate(() => {
    const c = document.createElement('canvas'); c.width = 64; c.height = 64;
    const g = c.getContext('webgl', { preserveDrawingBuffer: true });
    if (!g) return null;
    const RENDERER = 0x9246;
    const before = g.getParameter(RENDERER);
    const fill = () => { g.enable(g.SCISSOR_TEST); for (let i = 0; i < 64; i++) { g.scissor(i, 0, 1, 64); g.clearColor(i / 64, 0.5, 0.25, 1); g.clear(g.COLOR_BUFFER_BIT); } };
    const readAll = () => { const d = new Uint8Array(64 * 64 * 4); g.readPixels(0, 0, 64, 64, g.RGBA, g.UNSIGNED_BYTE, d); return d; };
    const rowsAlike = (d) => { for (let i = 256; i < d.length; i++) if (d[i] !== d[i % 256]) return false; return true; };
    fill(); const screen = rowsAlike(readAll());
    const t = g.createTexture(); g.bindTexture(g.TEXTURE_2D, t); g.texImage2D(g.TEXTURE_2D, 0, g.RGBA, 64, 64, 0, g.RGBA, g.UNSIGNED_BYTE, null);
    const f = g.createFramebuffer(); g.bindFramebuffer(g.FRAMEBUFFER, f); g.framebufferTexture2D(g.FRAMEBUFFER, g.COLOR_ATTACHMENT0, g.TEXTURE_2D, t, 0);
    fill(); const calculated = rowsAlike(readAll());
    return { before, screen, calculated };
  });
  check(gl && !gl.screen, 'WebGL picture read-back changed');
  check(gl && gl.calculated, 'WebGL calculations (framebuffer reads) exact');

  const fakeGpu = (name) => `for (const k of ['WebGLRenderingContext', 'WebGL2RenderingContext'])
    { const f = window[k].prototype.getParameter; window[k].prototype.getParameter = function (p) { return p === 0x9246 ? ${JSON.stringify(name)} : f.call(this, p); }; }`;
  for (const [real, shown] of [
    ['Adreno (TM) 740', 'Adreno (TM) 650'], ['Mali-G57 MC2', 'Mali-G78'], ['PowerVR Rogue GE8322', 'PowerVR Rogue GE8320'],
    ['ANGLE (Qualcomm, Adreno (TM) 619, OpenGL ES 3.2)', 'ANGLE (Qualcomm, Adreno (TM) 650, OpenGL ES 3.2)'],
    ['Apple GPU', 'Apple GPU'], [null, null],
  ]) {
    const g = await page('<body></body>', [fakeGpu(real), fp(1)]);
    check(await g.p.evaluate(() => document.createElement('canvas').getContext('webgl').getParameter(0x9246)) === shown, `graphics chip ${real} shown as ${shown}`);
    await g.p.close();
  }

  // Sound: a rendered tone changes per site, silence and a page's own buffers don't.
  const sound = async () => {
    const render = async (tone) => {
      const o = new OfflineAudioContext(1, 5000, 44100);
      if (tone) { const s = o.createOscillator(); s.type = 'triangle'; s.frequency.value = 10000; s.connect(o.destination); s.start(0); }
      return [...(await o.startRendering()).getChannelData(0)];
    };
    const own = new AudioBuffer({ length: 1000, sampleRate: 44100 }); own.getChannelData(0).fill(0.5);
    const a = await render(true), b = await render(true), silent = await render(false);
    return { a: a.join(), steady: a.join() === b.join(), silent: silent.every((v) => v === 0), own: own.getChannelData(0).every((v) => v === 0.5) };
  };
  const s1 = await a.p.evaluate(sound), s2 = await c.p.evaluate(sound);
  check(s1.steady && s1.a !== s2.a, 'rendered sound: steady on a site, different on another');
  check(s1.silent && s1.own, "silence and a page's own sound stay exact");
  const battery = await a.p.evaluate(async () => { const b = navigator.getBattery && await navigator.getBattery(); return b ? [b.charging, b.level, b.chargingTime, b.dischargingTime].join() : ''; });
  check(battery === 'true,1,0,Infinity', 'battery always full and charging');
  for (const x of [a, b, c]) await x.p.close();
}
{
  // An embedded tracker gets another answer on each site; a blank frame gives its parent's.
  const read1 = async (host) => {
    const { p } = await page('<body><iframe src="https://tracker.test/"></iframe><iframe></iframe></body>', [fp(7)], host,
      { others: { 'tracker.test': { contentType: 'text/html', body: '<body></body>' } } });
    await p.waitForTimeout(200);
    const tracker = p.frames().find((f) => f.url().includes('tracker'));
    const blank = p.frames().find((f) => f.url() === 'about:blank');
    const out = [await p.evaluate(drawAndRead), await tracker.evaluate(drawAndRead), await blank.evaluate(drawAndRead)];
    await p.close();
    return out;
  };
  const [topA, trackerA, blankA] = await read1('a.test'), [, trackerB] = await read1('b.test');
  check(trackerA !== trackerB && trackerA !== topA, 'an embedded tracker sees another device on each site');
  check(blankA === topA, 'a blank frame gives the same answer as its page');
}

// Video ads. The player is written the way Google's guide shows.
{
  const SDK = 'https://imasdk.googleapis.com/js/sdkloader/ima3.js';
  // A second of quiet sound as the "video", so it really plays.
  const setup = `
    const wav = (() => { const n = 8000, b = new ArrayBuffer(44 + n), v = new DataView(b), t = (o, s) => [...s].forEach((c, i) => v.setUint8(o + i, c.charCodeAt(0)));
      t(0, 'RIFF'); v.setUint32(4, 36 + n, true); t(8, 'WAVEfmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
      v.setUint32(24, 8000, true); v.setUint32(28, 8000, true); v.setUint16(32, 1, true); v.setUint16(34, 8, true); t(36, 'data'); v.setUint32(40, n, true);
      new Uint8Array(b, 44).fill(128); return URL.createObjectURL(new Blob([b], { type: 'audio/wav' })); })();
    const video = document.querySelector('video'); video.src = wav; video.muted = true; window.steps = [];`;
  const startAds = `
    const container = new google.ima.AdDisplayContainer(document.getElementById('ads'), video);
    const loader = new google.ima.AdsLoader(container);
    loader.getSettings().setVpaidMode(google.ima.ImaSdkSettings.VpaidMode.ENABLED);
    loader.addEventListener(google.ima.AdsManagerLoadedEvent.Type.ADS_MANAGER_LOADED, () => steps.push('ad'), false);
    loader.addEventListener(google.ima.AdErrorEvent.Type.AD_ERROR, (e) => { steps.push('no ad ' + e.getError().getErrorCode() + ' ' + e.getUserRequestContext().id); video.play(); }, false);
    const request = new google.ima.AdsRequest();
    request.adTagUrl = 'https://ads.test/vast'; request.linearAdSlotWidth = 640;
    request.setAdWillAutoPlay(true);
    container.initialize(); loader.requestAds(request, { id: 7 }); steps.push('asked');`;
  const body = '<body><video></video><div id="ads"></div>';
  const direct = `${body}<script src="${SDK}"></script><script>${setup}${startAds}</script></body>`;
  const lazy = `${body}<script>${setup}
    const s = document.createElement('script'); s.src = '${SDK}';
    s.onload = () => { steps.push('loaded'); ${startAds} }; s.onerror = () => steps.push('failed');
    document.head.append(s);</script></body>`;
  const empty = { others: { 'imasdk.googleapis.com': { contentType: 'text/plain', body: '' } } };
  const script = [read('video-ads.js')];
  const plays = async (html, scripts, options) => {
    const { p, errors } = await page(html, scripts, 'example.test', options);
    await p.waitForTimeout(600);
    const r = await p.evaluate(() => ({ steps: steps.join(', '), time: document.querySelector('video').currentTime }));
    await p.close();
    return { ...r, errors };
  };
  const without = await plays(direct, []);
  check(without.time === 0 && without.errors.length > 0, 'without the script, this player never starts (the test is a real one)');
  for (const [name, html, options, steps] of [
    ['SDK in the page, request blocked', direct, {}, 'asked, no ad 1009 7'],
    ['SDK in the page, empty answer (Android)', direct, empty, 'asked, no ad 1009 7'],
    ['SDK loaded later, request blocked', lazy, {}, 'loaded, asked, no ad 1009 7'],
    ['SDK loaded later, empty answer (Android)', lazy, empty, 'loaded, asked, no ad 1009 7'],
  ]) {
    const r = await plays(html, script, options);
    check(r.steps === steps && r.time > 0 && r.errors.length === 0, `${name}: video starts, no ad (${r.steps})`);
  }
  // The real SDK wins if it does load.
  const real = { others: { 'imasdk.googleapis.com': { contentType: 'text/javascript', body: 'window.google = window.google || {}; google.ima = google.ima || {}; google.ima.AdsLoader = function () { this.real = true; };' } } };
  {
    const { p } = await page(`${body}<script src="${SDK}"></script></body>`, script, 'example.test', real);
    check(await p.evaluate(() => new google.ima.AdsLoader().real === true), 'an SDK that was allowed to load is used');
    await p.close();
  }
  {
    const { p, errors } = await page(`${body}<script src="https://imasdk.googleapis.com/js/sdkloader/ima3_dai.js"></script><script>${setup}
      const m = new google.ima.dai.api.StreamManager(video);
      m.addEventListener([google.ima.dai.api.StreamEvent.Type.LOADED, google.ima.dai.api.StreamEvent.Type.ERROR], (e) => { steps.push(e.type); video.play(); }, false);
      const r = new google.ima.dai.api.LiveStreamRequest({ assetKey: 'x' }); m.requestStream(r); steps.push(r.assetKey);</script></body>`, script);
    await p.waitForTimeout(400);
    check(await p.evaluate(() => steps.join() === 'x,error' && document.querySelector('video').currentTime > 0) && !errors.length, 'stream with ads built in: player told to use its backup');
    await p.close();
  }
  {
    const { p, errors } = await page(`<body><script>
      window.apstag = { _Q: [], init() { this._Q.push(['i', arguments]); }, fetchBids() { this._Q.push(['f', arguments]); } };
      const s = document.createElement('script'); s.src = 'https://c.amazon-adsystem.com/aax2/apstag.js'; document.head.append(s);
      apstag.init({ pubID: '1' }); apstag.fetchBids({ slots: [] }, (bids) => { window.bids = bids; });</script></body>`, script);
    await p.waitForTimeout(300);
    check(await p.evaluate(() => Array.isArray(window.bids) && bids.length === 0) && !errors.length, 'Amazon ad auction: answered with no bids');
    await p.close();
  }
  // A player and a page with no ads: everything as if the script weren't there.
  const plain = `${body}<script>${setup} video.play(); window.hadGoogle = 'google' in window;</script><script src="https://cdn.test/broken.js" onerror="steps.push('broken')"></script></body>`;
  const look = () => ({ names: Object.getOwnPropertyNames(window).sort().join(), parse: JSON.parse.toString(), fetch: window.fetch.toString(), xhr: XMLHttpRequest.prototype.open.toString(), create: document.createElement.toString() });
  const p1 = await page(plain, []), p2 = await page(plain, script);
  await p2.p.waitForTimeout(500);
  check(JSON.stringify(await p1.p.evaluate(look)) === JSON.stringify(await p2.p.evaluate(look)), 'page without ads: no new names, no changed functions');
  check(await p2.p.evaluate(() => !hadGoogle && steps.join() === 'broken' && document.querySelector('video').currentTime > 0) && !p2.errors.length, 'player without ads: plays, and other failed scripts still report failure');
  await p1.p.close(); await p2.p.close();
  {
    const { p } = await page('<body><iframe src="https://player.test/"></iframe></body>', script, 'example.test',
      { others: { 'player.test': { contentType: 'text/html', body: direct } } });
    await p.waitForTimeout(700);
    const frame = p.frames().find((f) => f.url().includes('player.test'));
    check(await frame.evaluate(() => steps.join(', ')) === 'asked, no ad 1009 7', 'embedded player in a frame: works the same');
    await p.close();
  }
}

// YouTube.
{
  const { p, errors } = await page('<body></body>', [read('youtube.js')], 'www.youtube.com');
  const out = await p.evaluate(() => {
    const r = JSON.parse('{"playerResponse":{"adPlacements":[1],"videoDetails":{"id":"x"}},"adSlots":[2]}');
    window.ytInitialPlayerResponse = { playerAds: [1], streamingData: {} };
    return { r, w: window.ytInitialPlayerResponse };
  });
  check(!out.r.adSlots && !out.r.playerResponse.adPlacements && out.r.playerResponse.videoDetails.id === 'x', 'JSON ad keys removed, rest kept');
  check(!out.w.playerAds && out.w.streamingData, 'ytInitialPlayerResponse pruned');
  check(errors.length === 0, 'youtube script: no page errors');
  await p.close();
  const embed = await page('<body></body>', [read('youtube.js')], 'www.youtube-nocookie.com');
  check(await embed.p.evaluate(() => !JSON.parse('{"adSlots":[1]}').adSlots), 'embedded player address: covered too');
  await embed.p.close();
  const other = await page('<body></body>', [read('youtube.js')], 'notyoutube.com');
  check(await other.p.evaluate(() => !!JSON.parse('{"adSlots":[1]}').adSlots), 'other sites: untouched');
  await other.p.close();
}

await browser.close();
if (failed) { console.error(`${failed} check(s) failed`); process.exit(1); }
console.log('All page script checks passed');
