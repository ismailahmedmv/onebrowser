import WebKit

/// Turns off WebRTC in tabs that use a proxy, server or Tor. WebRTC talks to
/// other computers directly, which can show your real address to a site.
/// WebTransport goes too: WebKit in iOS 26.4 to 26.6 and 27.3 opens it outside
/// the proxy. A page's web workers still have it, as scripts can't get there.
/// Passkeys go in the tabs that use a proxy, server or Tor themselves: since
/// iOS 18 the system may ask a site which others share its passkeys, and it
/// does that directly.
/// Frames a page makes itself are guarded too, since a fresh frame's window
/// would otherwise hand WebRTC back. WebKit has no switch for WebRTC, so this
/// is as close as an app can get, not a promise: a script that runs in the
/// middle of adding a frame still gets there first. Keep in step with WEBRTC_GUARD in
/// android/.../TabManager.kt; tools/webrtc-guard-test.mjs checks it.
@MainActor
enum WebRTCGuard {
    static let source = """
    (() => {
      const names = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCDataChannel',
                     'RTCRtpSender', 'RTCRtpReceiver', 'RTCRtpTransceiver', 'RTCIceCandidate',
                     'RTCIceTransport', 'RTCDtlsTransport', 'RTCSctpTransport', 'RTCSessionDescription', 'WebTransport'];
      // False in the iPhone, iPad and Mac app's tabs with a proxy or Tor.
      const passkeys = true;
      if (!passkeys) names.push('PublicKeyCredential');
      // Kept from the start, because the page can replace them later.
      const { apply, defineProperty, getOwnPropertyDescriptor } = Reflect;
      const { has, add } = WeakSet.prototype;
      const listen = EventTarget.prototype.addEventListener;
      const windowOf = getOwnPropertyDescriptor(Document.prototype, 'defaultView').get;
      const guarded = new WeakSet();
      const foreign = new WeakSet();
      const insertions = [
        ['Node', ['appendChild', 'insertBefore', 'replaceChild']],
        ['Element', ['append', 'prepend', 'after', 'before', 'replaceWith', 'replaceChildren', 'moveBefore',
                     'insertAdjacentElement', 'insertAdjacentHTML', 'setHTML', 'setHTMLUnsafe']],
        ['CharacterData', ['after', 'before', 'replaceWith']],
        ['DocumentType', ['after', 'before', 'replaceWith']],
        ['DocumentFragment', ['append', 'prepend', 'replaceChildren', 'moveBefore']],
        ['ShadowRoot', ['setHTML', 'setHTMLUnsafe']],
        ['Document', ['append', 'prepend', 'replaceChildren', 'moveBefore', 'execCommand']],
        ['Range', ['insertNode', 'surroundContents']],
      ];
      // Guards a window's frames, and theirs. By number, which a page can't fake.
      // Another site's frame is out of the page's reach. Asking is slow, so that's
      // only asked again when a page has loaded somewhere.
      const guardFrames = (w, again) => {
        for (let i = 0; ; i++) {
          const f = w[i];
          if (!f) return;
          if (!again && apply(has, foreign, [f])) continue;
          try { guard(f); guardFrames(f, again); } catch (e) { apply(add, foreign, [f]); }
        }
      };
      const guardAll = (w, again) => {
        try { guardFrames(window, again); if (w !== window) guardFrames(w, again); } catch (e) {}
      };
      // An empty frame's load event runs while it's being added; be first.
      const onLoad = function () { guardAll(apply(windowOf, this, []), true); };
      const watch = (doc) => { try { apply(listen, doc, ['load', onLoad, true]); } catch (e) {} };
      // Takes WebRTC out of a window. A page can make an empty frame and use its
      // window before any script runs there, or borrow its functions, so every
      // way to reach or add a frame is watched in that window too.
      const guard = (w) => {
        const doc = w && w.document;
        if (!doc || apply(has, guarded, [doc])) return;
        apply(add, guarded, [doc]);
        for (let i = 0; i < names.length; i++) {
          try { defineProperty(w, names[i], { __proto__: null, value: undefined, writable: false, configurable: false }); } catch (e) {}
        }
        if (!passkeys) {
          try { defineProperty(w.Navigator.prototype, 'credentials', { __proto__: null, value: undefined, writable: false, configurable: false }); } catch (e) {}
        }
        const clean = () => guardAll(w, false);
        const getter = (type, prop, toWindow) => {
          try {
            const proto = w[type].prototype;
            const desc = getOwnPropertyDescriptor(proto, prop);
            defineProperty(proto, prop, {
              __proto__: null, configurable: false, enumerable: desc.enumerable,
              get() { const v = apply(desc.get, this, []); try { guard(toWindow(v)); } catch (e) {} return v; }
            });
          } catch (e) {}
        };
        const holders = ['HTMLIFrameElement', 'HTMLFrameElement', 'HTMLObjectElement'];
        for (let i = 0; i < holders.length; i++) {
          getter(holders[i], 'contentWindow', (v) => v);
          getter(holders[i], 'contentDocument', (v) => v && apply(windowOf, v, []));
        }
        // The same for the empty window that window.open hands back.
        const open = w.open;
        w.open = function (...args) { const v = apply(open, this, args); try { guard(v); } catch (e) {} return v; };
        const wrap = (type, name, after) => {
          const proto = w[type] && w[type].prototype;
          const original = proto && proto[name];
          if (typeof original !== 'function') return;
          proto[name] = function (...args) {
            let v;
            try { v = apply(original, this, args); } finally { after(this, v); }
            return v;
          };
        };
        for (let i = 0; i < insertions.length; i++) {
          for (let j = 0; j < insertions[i][1].length; j++) wrap(insertions[i][0], insertions[i][1][j], clean);
        }
        // These can start the document again, which drops its listeners, and
        // document.open can open a window too.
        const restarted = (d, v) => { watch(d); clean(); try { if (v !== d) guard(v); } catch (e) {} };
        const writers = ['open', 'write', 'writeln'];
        for (let i = 0; i < writers.length; i++) wrap('Document', writers[i], restarted);
        const setter = (type, prop) => {
          try {
            const proto = w[type].prototype;
            const desc = getOwnPropertyDescriptor(proto, prop);
            defineProperty(proto, prop, {
              __proto__: null, configurable: false, enumerable: desc.enumerable, get: desc.get,
              set(v) { try { apply(desc.set, this, [v]); } finally { clean(); } }
            });
          } catch (e) {}
        };
        setter('Element', 'innerHTML');
        setter('Element', 'outerHTML');
        setter('ShadowRoot', 'innerHTML');
        try { new w.MutationObserver(clean).observe(doc, { __proto__: null, childList: true, subtree: true }); } catch (e) {}
        watch(doc);
      };
      guard(window);
    })();
    """

    /// The same, and passkeys are off too.
    static let sourceWithoutPasskeys = source.replacingOccurrences(of: "const passkeys = true;", with: "const passkeys = false;")

    /// Runs before the page's own scripts, in every frame.
    static func script(passkeysOff: Bool) -> WKUserScript {
        WKUserScript(source: passkeysOff ? sourceWithoutPasskeys : source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }
}
