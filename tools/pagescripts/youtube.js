// One Browser: the video ad rules made for YouTube. They are part of "Block video
// ads"; on Android they have a setting of their own, off at first. YouTube sends its
// ads inside its own video data and from its own servers, so the general rules
// (video-ads.js and the blocklists) can't remove them; this script does, before
// YouTube's player sees them. Runs on youtube.com and YouTube's embedded player
// only, before the page's own scripts.
// The names below are YouTube's own, for data its player reads and boxes on its
// pages. Other blockers (uBlock Origin, Brave, EasyList) act on many of the same
// names, but none of their code or rule text is in this file. YouTube changes
// often: when ads come back, check the names on the live site (MAINTENANCE.md).
(() => {
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
  const adKeys = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams'];

  const prune = (obj, depth = 0) => {
    if (!obj || typeof obj !== 'object' || depth > 6) return obj;
    for (const key of adKeys) if (key in obj) delete obj[key];
    if (obj.playerResponse) prune(obj.playerResponse, depth + 1);
    if (Array.isArray(obj)) for (const item of obj) prune(item, depth + 1);
    else if (depth < 2) for (const key of Object.keys(obj)) if (key.endsWith('Response')) prune(obj[key], depth + 1);
    return obj;
  };

  // Responses read as JSON.
  const parse = JSON.parse;
  JSON.parse = function (...args) { return prune(parse.apply(this, args)); };
  const json = Response.prototype.json;
  Response.prototype.json = function (...args) { return json.apply(this, args).then(prune); };

  // The player response the page sets on window at load.
  for (const name of ['ytInitialPlayerResponse', 'ytInitialData']) {
    let value;
    try {
      Object.defineProperty(window, name, {
        configurable: true,
        get: () => value,
        set: (v) => { value = prune(v); },
      });
    } catch (e) {}
  }

  // Ad boxes in the page and over the player.
  const css = [
    'ytd-ad-slot-renderer', 'ytd-in-feed-ad-layout-renderer', 'ytd-promoted-sparkles-web-renderer',
    'ytd-display-ad-renderer', 'ytd-companion-slot-renderer', 'ytd-action-companion-ad-renderer',
    'ytd-banner-promo-renderer', 'ytd-statement-banner-renderer', 'ytd-player-legacy-desktop-watch-ads-renderer',
    '#masthead-ad', '#player-ads', '.ytp-ad-module', '.ytp-ad-overlay-container', '.video-ads',
    'ytm-promoted-sparkles-web-renderer', 'ytm-companion-ad-renderer', 'ytm-ad-slot-renderer',
    'ad-slot-renderer', 'ytm-promoted-video-renderer',
  ].join(',') + '{display:none!important}';
  const addStyle = () => {
    const style = document.createElement('style');
    style.textContent = css;
    (document.head || document.documentElement).appendChild(style);
  };
  if (document.documentElement) addStyle();
  else document.addEventListener('DOMContentLoaded', addStyle, { once: true });

  // If an ad still starts, skip to its end.
  setInterval(() => {
    const player = document.querySelector('.ad-showing video');
    if (player && isFinite(player.duration)) player.currentTime = player.duration;
    const skip = document.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button');
    if (skip) skip.click();
  }, 500);
})();
