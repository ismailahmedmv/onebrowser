// One Browser: "Block video ads". Runs on every site and in every frame, in the
// page's own world, before the page's scripts.
//
// Many video players show ads with Google's IMA SDK, a script loaded from
// Google. The blocklists stop that script, but some players then wait for it
// and never start the video. When a page asks for the SDK and doesn't get it,
// this script puts a small stand-in in its place. The stand-in answers every
// request for ads with the SDK's own "no ads this time" error, which players
// must handle anyway, so they go straight to the video. Amazon's ad auction
// (apstag), which players often wait for first, gets "no bids" the same way.
//
// Nothing happens on a page that doesn't ask for those scripts: no new names
// on window and no changed browser functions. Ads that a site puts into the
// video itself on its server can't be told apart here and stay.
//
// It follows the public interface that Google documents for the IMA SDK for HTML5
// (developers.google.com/interactive-media-ads). None of it comes from Google's
// code or from another blocker.
(() => {
  const IMA = /^https?:\/\/(imasdk\.googleapis\.com\/js\/sdkloader|s0\.2mdn\.net\/instream\/html5)\/ima3(_dai|_debug)?\.js([?#]|$)/i;
  const APSTAG = /^https?:\/\/[\w.-]+\.amazon-adsystem\.com\/(aax2\/)?apstag\.js([?#]|$)/i;

  const nothing = () => {};
  // A page's own handler may throw; that must not stop the next one.
  const run = (f, ...args) => { try { f(...args); } catch (e) { setTimeout(() => { throw e; }); } };
  // names('AD_ERROR STARTED') -> { AD_ERROR: 'adError', STARTED: 'started' }
  const names = (list) => Object.fromEntries(list.split(' ').map((name) =>
    [name, name.toLowerCase().replace(/_(\w)/g, (m, c) => c.toUpperCase())]));

  const makeIma = () => {
    class Events {
      #handlers = [];
      addEventListener(types, handler, options, scope) {
        for (const type of [].concat(types)) this.#handlers.push({ type, handler, scope });
      }
      removeEventListener(types, handler) {
        this.#handlers = this.#handlers.filter((h) => h.handler !== handler || ![].concat(types).includes(h.type));
      }
      // Always later, never while the page is still setting up.
      _send(event) {
        setTimeout(() => {
          for (const { type, handler, scope } of [...this.#handlers]) {
            if (type !== event.type || !handler) continue;
            if (typeof handler === 'function') run(() => handler.call(scope || this, event));
            else if (typeof handler.handleEvent === 'function') run(() => handler.handleEvent(event));
          }
        });
      }
    }
    // A class with a getX and setX for each setting, which only remembers it.
    const settings = (list) => {
      const Settings = class {};
      for (const name of list.split(' ')) {
        const values = new WeakMap();
        const cap = name[0].toUpperCase() + name.slice(1);
        Settings.prototype['set' + cap] = function (value) { values.set(this, value); };
        Settings.prototype['get' + cap] = function () { return values.has(this) ? values.get(this) : null; };
        Settings.prototype['is' + cap] = function () { return !!values.get(this); };
      }
      return Settings;
    };

    class AdError extends Error {
      getErrorCode() { return 1009; }  // VAST_EMPTY_RESPONSE
      getVastErrorCode() { return 303; }  // VAST: no ads after following every wrapper
      getInnerError() { return null; }
      getMessage() { return this.message; }
      getType() { return 'adLoadError'; }
      toString() { return `AdError ${this.getErrorCode()}: ${this.message}`; }
    }
    AdError.ErrorCode = {
      VIDEO_PLAY_ERROR: 400, FAILED_TO_REQUEST_ADS: 1005, REQUIRED_LISTENERS_NOT_ADDED: 900, VAST_LOAD_TIMEOUT: 301,
      VAST_NO_ADS_AFTER_WRAPPER: 303, VAST_MEDIA_LOAD_TIMEOUT: 402, VAST_TOO_MANY_REDIRECTS: 302, VAST_ASSET_NOT_FOUND: 1007,
      VAST_LINEAR_ASSET_MISMATCH: 403, VAST_NONLINEAR_ASSET_MISMATCH: 503, VAST_SCHEMA_VALIDATION_ERROR: 101,
      VAST_TRAFFICKING_ERROR: 200, VAST_UNSUPPORTED_VERSION: 102, VAST_WRAPPER_ERROR: 300, VAST_EMPTY_RESPONSE: 1009,
      UNKNOWN_AD_RESPONSE: 1010, UNKNOWN_ERROR: 900, UNSUPPORTED_LOCALE: 1011, ADS_REQUEST_NETWORK_ERROR: 1012,
      INVALID_AD_TAG: 1013, STREAM_INITIALIZATION_FAILED: 1020, ASSET_FALLBACK_FAILED: 1021, INVALID_ARGUMENTS: 1101,
      AUTOPLAY_DISALLOWED: 1205, VPAID_ERROR: 901,
    };
    AdError.Type = { AD_LOAD: 'adLoadError', AD_PLAY: 'adPlayError' };

    class AdErrorEvent {
      type = 'adError';
      #context;
      constructor(context) { this.#context = context; }
      getError() { return new AdError('The VAST response document is empty.'); }
      getUserRequestContext() { return this.#context; }
    }
    AdErrorEvent.Type = { AD_ERROR: 'adError' };

    class AdEvent {}
    AdEvent.Type = names('AD_BREAK_FETCH_ERROR AD_BREAK_READY AD_BUFFERING AD_CAN_PLAY AD_METADATA AD_PROGRESS ' +
      'ALL_ADS_COMPLETED CLICK COMPLETE CONTENT_PAUSE_REQUESTED CONTENT_RESUME_REQUESTED DURATION_CHANGE EXPANDED_CHANGED ' +
      'FIRST_QUARTILE IMPRESSION INTERACTION LINEAR_CHANGED LOADED LOG MIDPOINT PAUSED RESUMED SKIPPABLE_STATE_CHANGED ' +
      'SKIPPED STARTED THIRD_QUARTILE USER_CLOSE VIDEO_CLICKED VIDEO_ICON_CLICKED VIEWABLE_IMPRESSION VOLUME_CHANGED VOLUME_MUTED');
    class AdsManagerLoadedEvent {}
    AdsManagerLoadedEvent.Type = { ADS_MANAGER_LOADED: 'adsManagerLoaded' };

    class CustomContentLoadedEvent {}
    CustomContentLoadedEvent.Type = names('CUSTOM_CONTENT_LOADED');

    const ImaSdkSettings = settings('autoPlayAdBreaks companionBackfill cookiesEnabled disableCustomPlaybackForIOS10Plus ' +
      'disableFlashAds featureFlags locale numRedirects playerType playerVersion ppid sessionId vpaidAllowed vpaidMode');
    ImaSdkSettings.CompanionBackfillMode = { ALWAYS: 'always', ON_MASTER_AD: 'on_master_ad' };
    ImaSdkSettings.VpaidMode = { DISABLED: 0, ENABLED: 1, INSECURE: 2 };

    class AdDisplayContainer { initialize() {} setPauseAdSlot() {} destroy() {} }
    class AdsLoader extends Events {
      #settings = ima.settings;
      requestAds(request, context) { this._send(new AdErrorEvent(context)); }
      getSettings() { return this.#settings; }
      getVersion() { return ima.VERSION; }
      contentComplete() {}
      destroy() {}
    }
    class CompanionAdSelectionSettings {}
    CompanionAdSelectionSettings.CreativeType = { ALL: 'All', FLASH: 'Flash', IMAGE: 'Image' };
    CompanionAdSelectionSettings.ResourceType = { ALL: 'All', HTML: 'Html', IFRAME: 'IFrame', STATIC: 'Static' };
    CompanionAdSelectionSettings.SizeCriteria =
      { IGNORE: 'IgnoreSize', SELECT_EXACT_MATCH: 'SelectExactMatch', SELECT_NEAR_MATCH: 'SelectNearMatch', SELECT_FLUID: 'SelectFluid' };

    // Ads that Google's servers put into the stream (DAI). The error tells the
    // player to use its backup video, which has none.
    class StreamEvent {
      type = 'error';
      getStreamData() { return { errorMessage: 'The stream is not available.' }; }
      getAd() { return null; }
    }
    StreamEvent.Type = names('AD_BREAK_ENDED AD_BREAK_STARTED AD_PERIOD_ENDED AD_PERIOD_STARTED AD_PROGRESS CLICK COMPLETE ' +
      'CUEPOINTS_CHANGED ERROR FIRST_QUARTILE LOADED MIDPOINT PAUSED RESUMED SKIPPABLE_STATE_CHANGED SKIPPED STARTED ' +
      'STREAM_INITIALIZED THIRD_QUARTILE VIDEO_CLICKED');
    class StreamManager extends Events {
      requestStream() { this._send(new StreamEvent()); }
      contentTimeForStreamTime(time) { return time; }
      streamTimeForContentTime(time) { return time; }
      previousCuePointForStreamTime() { return null; }
      onTimedMetadata() {} processMetadata() {} loadStreamMetadata() {} replaceAdTagParameters() {}
      setClickElement() {} focus() {} reset() {} destroy() {}
    }
    const request = () => class { constructor(values) { Object.assign(this, values); } };

    const ima = {
      VERSION: '3.0.0',
      settings: new ImaSdkSettings(),
      ImaSdkSettings, AdDisplayContainer, AdsLoader, AdError, AdErrorEvent, AdEvent, AdsManagerLoadedEvent,
      CustomContentLoadedEvent, CompanionAdSelectionSettings,
      AdsRequest: class { setAdWillAutoPlay() {} setAdWillPlayMuted() {} setContinuousPlayback() {} },
      AdsRenderingSettings: class {},
      UiElements: { AD_ATTRIBUTION: 'adAttribution', COUNTDOWN: 'countdown' },
      ViewMode: { NORMAL: 'normal', FULLSCREEN: 'fullscreen' },
      OmidAccessMode: { FULL: 'full', DOMAIN: 'domain', LIMITED: 'limited' },
      OmidVerificationVendor: { GOOGLE: 9, OTHER: 1 },
      dai: { api: {
        StreamManager, StreamEvent, UiSettings: settings('locale'), StreamRequest: request(), LiveStreamRequest: request(),
        VODStreamRequest: request(), PodStreamRequest: request(), PodVodStreamRequest: request(),
      } },
    };
    return ima;
  };

  // Each returns whether the page now has the thing it asked for.
  const giveIma = () => {
    if (!window.google) window.google = {};
    if (!window.google.ima) window.google.ima = makeIma();
    return !!window.google.ima;
  };
  const giveApstag = () => {
    // Amazon's own snippet leaves a queue at window.apstag until the script loads.
    const queue = window.apstag && window.apstag._Q;
    if (window.apstag && !queue) return true;
    const answer = (args) => { if (typeof args[1] === 'function') setTimeout(() => args[1]([])); };
    window.apstag = {
      init(...args) { answer(args); },
      fetchBids(...args) { answer(args); },
      setDisplayBids: nothing,
      targetingKeys: () => [],
    };
    for (const [, args] of queue || []) if (args) answer(args);
    return true;
  };
  const standIn = (script) => {
    if (!script || script.localName !== 'script' || !script.src) return false;
    try {
      if (IMA.test(script.src)) return giveIma();
      if (APSTAG.test(script.src)) return giveApstag();
    } catch (e) {}
    return false;
  };

  // A blocked script reports an error, or on Android loads as an empty file.
  // Seen here first, the page is told that it loaded.
  document.addEventListener('load', (event) => { standIn(event.target); }, true);
  document.addEventListener('error', (event) => {
    if (!standIn(event.target)) return;
    event.stopImmediatePropagation();
    event.target.dispatchEvent(new Event('load'));
  }, true);

  // A script written into the page's HTML is used by the very next one, which
  // can run before the error arrives. If the real script does load, it puts
  // its own parts over the stand-in's.
  const observer = new MutationObserver((changes) => {
    for (const change of changes) {
      for (const node of change.addedNodes) if (node.localName === 'script' && IMA.test(node.src)) standIn(node);
    }
  });
  observer.observe(document, { childList: true, subtree: true });
  document.addEventListener('DOMContentLoaded', () => observer.disconnect(), { once: true });
})();
