// One Browser: gives sites less to recognise this device by. Pictures read back
// from a canvas and sound rendered off-line get tiny, invisible changes. They
// stay the same on a site for this session, but differ between sites and
// sessions, so a fingerprint can't follow you.
// Runs in every frame, in the page's own world, before the page's scripts.
// The app replaces the seed below with a number it makes fresh at each launch.
//
// What it can't do: page scripts don't run in web workers, so a canvas or the
// core count read in a worker is the real one. A page can also borrow the real
// functions from an empty frame it has just made. And a page that looks hard for
// changed functions can still tell that protection is on.
(() => {
  const sessionSeed = __ONE_SEED__ >>> 0;
  // Kept from the start, because the page can replace them later.
  const { apply, defineProperty, getOwnPropertyDescriptor } = Reflect;
  const { min, trunc, imul } = Math;

  // One key per site you visit and per frame origin, so an embedded tracker
  // gets a different answer on each site it's embedded in. A blank frame has
  // its parent's origin and so gives its parent's answers.
  const ancestors = location.ancestorOrigins;
  const topOrigin = ancestors && ancestors.length ? ancestors[ancestors.length - 1] : self.origin;
  let siteSeed = sessionSeed;
  for (const c of topOrigin + '|' + self.origin) siteSeed = imul(siteSeed ^ c.charCodeAt(0), 2654435761) >>> 0;
  // A whole number from the seed and a position (MurmurHash3's finaliser).
  const hash = (a, b = 0) => {
    let x = (siteSeed + imul(a + 1, 0x9e3779b1) + imul(b + 1, 0x85ebca77)) >>> 0;
    x = imul(x ^ (x >>> 16), 0x85ebca6b);
    x = imul(x ^ (x >>> 13), 0xc2b2ae35);
    return (x ^ (x >>> 16)) >>> 0;
  };
  // The same, from -0.5 to 0.5.
  const jitter = (a) => hash(a) / 4294967296 - 0.5;

  // Changed functions are proxies of the browser's own, so their name, length
  // and errors stay right. toString answers with the original's text.
  const originals = new WeakMap();
  const originalOf = originals.get.bind(originals);
  const proxy = (original, handler) => {
    const changed = new Proxy(original, { apply: handler });
    originals.set(changed, original);
    return changed;
  };
  const change = (owner, name, kind, handler) => {
    try {
      const d = owner && getOwnPropertyDescriptor(owner, name);
      if (!d || !d.configurable || typeof d[kind] !== 'function') return;
      d[kind] = proxy(d[kind], handler);
      defineProperty(owner, name, d);
    } catch (e) {}
  };
  const method = (owner, name, handler) => change(owner, name, 'value', handler);
  const getter = (owner, name, handler) => change(owner, name, 'get', handler);
  const proto = (name) => (typeof window[name] === 'function' ? window[name].prototype : null);
  method(Function.prototype, 'toString', (original, self, args) => apply(original, originalOf(self) || self, args));

  // Pictures. In each row, at most one pixel in every 16 gets the lowest bit of
  // one colour set to a fixed value. Reading twice, or reading part of a
  // picture, gives the same answer. Left alone, because a change there would
  // show or break something: see-through pixels, one-colour areas, and small
  // reads (colour pickers, and games that find what you clicked by its colour).
  const SMALL = 256;
  const noise = (data, width, height, left, rowAt) => {
    let changed = false;
    if (width * height <= SMALL || data.length < width * height * 4) return changed;
    for (let row = 0; row < height; row++) {
      const y = rowAt(row);
      for (let cell = left >> 4; cell <= (left + width - 1) >> 4; cell++) {
        const r = hash(cell, y);
        if (r & 1) continue;
        const x = (cell << 4) + 1 + ((r >>> 1) % 14) - left;
        if (x < 1 || x > width - 2) continue;
        const i = (row * width + x) * 4;
        if (data[i + 3] === 0) continue;
        const same = (j) => data[i] === data[j] && data[i + 1] === data[j + 1] &&
          data[i + 2] === data[j + 2] && data[i + 3] === data[j + 3];
        if (same(i - 4) && same(i + 4)) continue;
        const at = i + ((r >>> 8) % 3);
        const value = (data[at] & 254) | ((r >>> 12) & 1);
        if (value !== data[at]) { data[at] = value; changed = true; }
      }
    }
    return changed;
  };

  const readers = [];
  for (const name of ['CanvasRenderingContext2D', 'OffscreenCanvasRenderingContext2D']) {
    const owner = proto(name);
    if (!owner) continue;
    readers.push([owner, owner.getImageData]);
    method(owner, 'getImageData', (original, self, args) => {
      const image = apply(original, self, args);
      if (image.data instanceof Uint8ClampedArray) {
        const x = trunc(args[0]) + min(0, trunc(args[2]));
        const y = trunc(args[1]) + min(0, trunc(args[3]));
        noise(image.data, image.width, image.height, x, (row) => y + row);
      }
      return image;
    });
  }
  // Saving a canvas as a picture: the changes go into a copy, never on screen.
  // Very large pictures (photo editors) are saved as they are.
  const noisyCopy = (canvas, makeCopy) => {
    try {
      const { width, height } = canvas;
      if (width * height <= SMALL || width * height > 4000000) return canvas;
      const copy = makeCopy(width, height);
      const context = copy.getContext('2d', { willReadFrequently: true });
      context.drawImage(canvas, 0, 0);
      const read = readers.find(([owner]) => owner.isPrototypeOf(context))[1];
      const image = apply(read, context, [0, 0, width, height]);
      if (!noise(image.data, width, height, 0, (row) => row)) return canvas;
      context.putImageData(image, 0, 0);
      return copy;
    } catch (e) { return canvas; }  // for example a canvas the page may not read
  };
  const elementCopy = (width, height) => {
    const copy = document.createElement('canvas');
    copy.width = width; copy.height = height;
    return copy;
  };
  const canvasProto = proto('HTMLCanvasElement');
  for (const name of ['toDataURL', 'toBlob']) {
    method(canvasProto, name, (original, self, args) => apply(original, noisyCopy(self, elementCopy), args));
  }
  method(proto('OffscreenCanvas'), 'convertToBlob', (original, self, args) =>
    apply(original, noisyCopy(self, (width, height) => new OffscreenCanvas(width, height)), args));

  // WebGL. The graphics chip's exact model becomes a common one from the same
  // maker; Apple's browsers already say just "Apple GPU".
  const RENDERER = 0x9246, FRAMEBUFFER_BINDING = 0x8ca6, RGBA = 0x1908, UNSIGNED_BYTE = 0x1401;
  const commonChip = (name) => name
    .replace(/Adreno \(TM\) \d+\w*/, 'Adreno (TM) 650')
    .replace(/Mali-\w+( M[CP]\d+)?/, 'Mali-G78')
    .replace(/PowerVR ([A-Z][a-z]+) [\w-]+/, 'PowerVR Rogue GE8320')
    .replace(/Xclipse \d+/, 'Xclipse 920')
    .replace(/ V@[\d.]+( \(GIT@[^)]*\))?/, '');
  for (const owner of [proto('WebGLRenderingContext'), proto('WebGL2RenderingContext')]) {
    if (!owner) continue;
    const getParameter = owner.getParameter;
    method(owner, 'getParameter', (original, self, args) => {
      const value = apply(original, self, args);
      return args[0] === RENDERER && typeof value === 'string' ? commonChip(value) : value;
    });
    method(owner, 'readPixels', (original, self, args) => {
      const result = apply(original, self, args);
      const [x, y, width, height, format, type, out, offset] = args;
      // Only the picture itself: a page that calculates on the graphics chip
      // reads its numbers from a framebuffer, and those must stay exact.
      if (format === RGBA && type === UNSIGNED_BYTE && (out instanceof Uint8Array || out instanceof Uint8ClampedArray) &&
          apply(getParameter, self, [FRAMEBUFFER_BINDING]) === null) {
        // WebGL counts rows from the bottom.
        const top = self.drawingBufferHeight - 1 - trunc(y);
        noise(offset ? out.subarray(offset) : out, trunc(width), trunc(height), trunc(x), (row) => top - row);
      }
      return result;
    });
  }

  // Sound: only what a page renders off-line, which is how sound fingerprints
  // are made. Its volume wavers by less than a hundredth of a percent.
  const changedSound = new WeakSet();
  const changeSound = (buffer) => {
    try {
      if (!buffer || changedSound.has(buffer)) return buffer;
      changedSound.add(buffer);
      for (let channel = 0; channel < buffer.numberOfChannels; channel++) {
        const data = buffer.getChannelData(channel);
        for (let start = 0; start < data.length; start += 128) {
          const volume = 1 + jitter(start) * 5e-5;
          for (let i = start, end = min(start + 128, data.length); i < end; i++) data[i] *= volume;
        }
      }
    } catch (e) {}
    return buffer;
  };
  method(proto('OfflineAudioContext'), 'startRendering', (original, self, args) => {
    const rendering = apply(original, self, args);
    return rendering && rendering.then ? rendering.then(changeSound) : rendering;
  });
  getter(proto('OfflineAudioCompletionEvent'), 'renderedBuffer', (original, self, args) =>
    changeSound(apply(original, self, args)));
  method(proto('AnalyserNode'), 'getFloatFrequencyData', (original, self, args) => {
    const result = apply(original, self, args);
    const data = args[0];
    for (let i = 0; i < data.length; i += 7) data[i] += jitter(i) * 0.1;
    return result;
  });

  // Hardware details that narrow a device down get one common answer. The
  // browser's own getter runs first, so a wrong call still fails as usual.
  const always = (owner, name, answer) => getter(owner, name, (original, self, args) => {
    apply(original, self, args);
    return answer;
  });
  always(proto('Navigator'), 'hardwareConcurrency', 4);
  always(proto('Navigator'), 'deviceMemory', 4);
  // A full battery on the charger, which is also what a desktop PC says.
  const battery = proto('BatteryManager');
  always(battery, 'charging', true);
  always(battery, 'level', 1);
  always(battery, 'chargingTime', 0);
  always(battery, 'dischargingTime', Infinity);
})();
