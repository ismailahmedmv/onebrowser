
// One Browser: turns the open page into a plain reading page. The result is a
// whole HTML document, or null when the page has no article. Scripts can't
// run in it (Content-Security-Policy).
(() => {
  const article = new Readability(document.cloneNode(true), { charThreshold: 300 }).parse();
  if (!article || !article.content || (article.textContent || '').trim().length < 500) return null;
  const esc = (s) => String(s || '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  const css = `
    :root { color-scheme: light dark; --text: #1d1d1f; --muted: #6e6e73; --bg: #fbfaf7; --link: #c2410c; }
    @media (prefers-color-scheme: dark) { :root { --text: #e8e6e3; --muted: #9a9a9f; --bg: #1c1c1e; --link: #fb923c; } }
    body { font: 19px/1.6 -apple-system, "Roboto Serif", Georgia, serif; color: var(--text); background: var(--bg);
           max-width: 40em; margin: 0 auto; padding: 24px 20px 64px; overflow-wrap: break-word; }
    h1 { font: 700 1.6em/1.25 -apple-system, system-ui, sans-serif; margin: 0.4em 0; }
    .byline, figcaption { color: var(--muted); font-size: 0.85em; }
    a { color: var(--link); }
    img, video, figure { max-width: 100%; height: auto; }
    pre, code { white-space: pre-wrap; font-size: 0.85em; }
    blockquote { border-left: 3px solid var(--muted); margin-left: 0; padding-left: 1em; color: var(--muted); }
    table { border-collapse: collapse; max-width: 100%; display: block; overflow-x: auto; }`;
  return '<!doctype html><html><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width, initial-scale=1">' +
    '<meta http-equiv="Content-Security-Policy" content="script-src \'none\'; object-src \'none\'">' +
    '<title>' + esc(article.title) + '</title><style>' + css + '</style></head><body>' +
    '<h1>' + esc(article.title) + '</h1>' +
    (article.byline ? '<p class="byline">' + esc(article.byline) + '</p>' : '') +
    article.content + '</body></html>';
})();
