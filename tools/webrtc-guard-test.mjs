// Checks the WebRTC guard: the iOS and Android copies match, and frames a
// page makes itself lose WebRTC too. Needs Node and Playwright's Chromium.
//   node tools/webrtc-guard-test.mjs
import fs from 'fs';
import path from 'path';
import { playwright } from './playwright.mjs';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const swift = fs.readFileSync(path.join(root, 'ios/PrivacyBrowser/Networking/WebRTCGuard.swift'), 'utf8');
const kotlin = fs.readFileSync(path.join(root, 'android/app/src/main/java/app/privacybrowser/browser/TabManager.kt'), 'utf8');
const fromSwift = swift.split('static let source = """\n')[1].split('\n    """')[0]
  .split('\n').map((l) => l.replace(/^    /, '')).join('\n');
const fromKotlin = kotlin.split('const val WEBRTC_GUARD = """')[1].split('"""')[0];
if (fromSwift.trim() !== fromKotlin.trim()) {
  console.error('FAIL: the iOS and Android guards differ');
  process.exit(1);
}

const browser = await playwright.chromium.launch();
// Run the guard in the top frame only, as the worst case for frames.
const guardedPage = async () => {
  const page = await browser.newPage();
  await page.route('**/*', (r) => r.fulfill({ contentType: 'text/html', body: '<p>test</p>' }));
  await page.goto('https://example.test/');
  await page.evaluate(fromSwift);
  return page;
};
const result = await (await guardedPage()).evaluate(() => {
  const out = {};
  const last = () => typeof window[window.length - 1].RTCPeerConnection;
  out.top = typeof window.RTCPeerConnection;
  out.webTransport = typeof window.WebTransport;
  const a = document.createElement('iframe'); document.body.appendChild(a);
  out.contentWindow = typeof a.contentWindow.RTCPeerConnection;
  out.webTransportInFrame = typeof a.contentWindow.WebTransport;
  document.body.appendChild(document.createElement('iframe')); out.appendChild = last();
  document.body.append(document.createElement('iframe')); out.append = last();
  const d = document.createElement('div'); d.innerHTML = '<iframe></iframe>'; document.body.append(d); out.innerHTML = last();
  document.body.insertAdjacentHTML('beforeend', '<iframe></iframe>'); out.insertAdjacentHTML = last();
  document.body.innerHTML += '<iframe></iframe>'; out.bodyInnerHTML = last();
  const frame = () => document.createElement('iframe');
  const text = () => { const t = document.createTextNode('x'); document.body.appendChild(t); return t; };
  text().after(frame()); out.textAfter = last();
  text().replaceWith(frame()); out.textReplaceWith = last();
  const r = document.createRange(); r.selectNodeContents(document.body); r.collapse(false);
  r.insertNode(frame()); out.rangeInsertNode = last();
  const r2 = document.createRange(); r2.selectNode(text()); r2.surroundContents(document.createElement('b'));
  const f = document.createDocumentFragment(); f.append(frame()); document.body.appendChild(f); out.fragment = last();
  const root = document.createElement('html'); root.append(document.createElement('body')); root.lastChild.append(frame());
  document.replaceChild(root, document.documentElement); out.documentReplace = last();
  document.body.contentEditable = 'true'; document.body.focus();
  const n = window.length; document.execCommand('insertHTML', false, '<iframe></iframe>'); if (window.length > n) out.execCommand = last();
  // Through a frame's own functions and frames, and after the page swaps built-ins.
  const host = frame(); document.body.appendChild(host); const w1 = host.contentWindow;
  w1.document.body.appendChild(w1.document.createElement('iframe')); out.nested = typeof w1[0].RTCPeerConnection;
  w1.Node.prototype.appendChild.call(document.body, frame()); out.borrowed = last();
  w1.document.body.firstChild.contentWindow.document.body.append(frame()); out.nestedTwice = typeof w1[0][0].RTCPeerConnection;
  const loaded = frame(); loaded.onload = () => { out.loadEvent = last(); }; document.body.appendChild(loaded);
  window.length = 0; document.body.appendChild(frame()); out.fakeLength = typeof window[document.querySelectorAll('iframe').length - 1].RTCPeerConnection;
  let leaked; const { apply } = Function.prototype;
  Function.prototype.apply = function (...a) { leaked = this; return Reflect.apply(apply, this, a); };
  WeakSet.prototype.has = () => true;
  const last2 = frame(); document.body.appendChild(last2); out.swappedBuiltIns = leaked ? 'function' : typeof last2.contentWindow.RTCPeerConnection;
  const w = window.open('about:blank'); out.windowOpen = w ? typeof w.RTCPeerConnection : 'undefined'; if (w) w.close();
  return out;
});
// Ways that change the page for good, each on its own page.
const alone = {
  inheritedGetter: () => {
    Object.prototype.get = undefined; document.body.append(document.createElement('iframe'));
    return typeof window[0].RTCPeerConnection;
  },
  swappedIterator: () => {
    Array.prototype[Symbol.iterator] = function* () {};
    document.body.appendChild(document.createElement('iframe'));
    const real = document.createElement('iframe'); real.src = '/x';
    window[0].Node.prototype.appendChild.call(document.body, real);
    return typeof window[1].RTCPeerConnection;
  },
  documentOpensWindow: () => typeof document.open('about:blank', '_blank', 'popup')?.RTCPeerConnection,
  restartedDocument: () => {
    document.open(); document.write('<body></body>'); document.close();
    let found; const f = document.createElement('iframe'); f.onload = () => { found = typeof window[0].RTCPeerConnection; };
    document.body.appendChild(f); return found;
  },
  backFromAnotherSite: async () => {
    const f = document.createElement('iframe'); const loaded = () => new Promise((done) => { f.onload = done; });
    f.src = 'https://other.test/'; document.body.appendChild(f); await loaded();
    document.body.append('x'); f.src = 'about:blank'; await loaded();
    return typeof window[0].RTCPeerConnection;
  },
};
for (const [name, way] of Object.entries(alone)) result[name] = await (await guardedPage()).evaluate(way);

// With passkeys off, as in the iPhone app's tabs with a proxy; without, they stay.
const passkeysOff = fromSwift.replace('const passkeys = true;', 'const passkeys = false;');
const passkeys = () => {
  document.body.append(document.createElement('iframe'));
  return [window, window[0]].map((w) => `${typeof w.navigator.credentials} ${typeof w.PublicKeyCredential}`).join(', ');
};
const guardedWithout = await browser.newPage();
await guardedWithout.route('**/*', (r) => r.fulfill({ contentType: 'text/html', body: '<p>test</p>' }));
await guardedWithout.goto('https://example.test/');
await guardedWithout.evaluate(passkeysOff);
const without = await guardedWithout.evaluate(passkeys), withThem = await (await guardedPage()).evaluate(passkeys);
if (without !== 'undefined undefined, undefined undefined' || withThem !== 'object function, object function') {
  console.error(`FAIL: passkeys are "${without}" when off and "${withThem}" when on`);
  process.exit(1);
}

// Adding to a page with other sites' frames has to stay quick.
const took = await (await guardedPage()).evaluate(async () => {
  for (let i = 0; i < 10; i++) {
    const f = document.createElement('iframe'); f.src = `https://other${i}.test/`;
    await new Promise((done) => { f.onload = done; document.body.appendChild(f); });
  }
  const start = performance.now();
  for (let i = 0; i < 20000; i++) document.body.appendChild(document.createElement('i'));
  return performance.now() - start;
});
await browser.close();
if (took > 1000) {
  console.error(`FAIL: adding 20,000 elements took ${Math.round(took)} ms`);
  process.exit(1);
}
const leaks = Object.entries(result).filter(([, v]) => v !== 'undefined');
if (leaks.length) {
  console.error('FAIL: WebRTC still reachable via', leaks.map(([k]) => k).join(', '));
  process.exit(1);
}
console.log('OK: guards match, and', Object.keys(result).length, `ways of reaching WebRTC are closed (20,000 elements in ${Math.round(took)} ms)`);
