// One Browser: answers cookie pop-ups with "reject" and hides the ones it
// can't answer. Runs in every frame. It presses the reject button of known
// consent tools. In other pop-ups it presses a button only if the button says
// reject, the box around it talks about cookies, and nothing is typed there.
// So "Deny" on a page that asks to share your account is never pressed.
(() => {
  // "Reject all" buttons of the common consent tools.
  const reject = [
    '#onetrust-reject-all-handler', '.ot-pc-refuse-all-handler',
    '#CybotCookiebotDialogBodyButtonDecline', '#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll',
    '#didomi-notice-disagree-button', '.didomi-continue-without-agreeing',
    '#truste-consent-required', '.fc-cta-do-not-consent', '.iubenda-cs-reject-btn', '#axeptio_btn_dismiss',
    'button.sp_choice_type_13', '.cky-btn-reject', '.cmplz-deny', '#wt-cli-reject-btn',
    '[data-cookiefirst-action="reject"]', '.osano-cm-denyAll', '#ccc-reject-settings',
    '.klaro .cm-btn-decline', '#cookiescript_reject', '.moove-gdpr-infobar-reject-btn',
    '.cmpboxbtnno', '#cmpbntnotxt', '.cc-deny', '#cookie_action_close_header_reject',
    'button[data-tid="banner-decline"]', '.js-cookie-consent-reject', '#tarteaucitronAllDenied2',
  ].join(',');
  // The same button in this tool can say "reject" or "more options".
  const rejectIfItSaysSo = '.qc-cmp2-summary-buttons button[mode="secondary"]';
  // Usercentrics keeps its buttons in a shadow root.
  const shadowHosts = '#usercentrics-root, #usercentrics-cmp-ui';
  const shadowReject = '[data-testid="uc-deny-all-button"], [data-action-type="deny"]';
  // iubenda's newer pop-up is made of parts inside parts, each with its own shadow root.
  const nestedHosts = 'tb-banner-wrapper';
  // Boxes to hide when there was nothing to press.
  const boxes = [
    '#onetrust-consent-sdk', '#CybotCookiebotDialog', '#didomi-host', '.qc-cmp2-container',
    '#usercentrics-root', '#usercentrics-cmp-ui', '#truste-consent-track', '.fc-consent-root', '#iubenda-cs-banner',
    '.cky-consent-container', '.cmplz-cookiebanner', '#cookie-law-info-bar', '.osano-cm-window',
    '#cmpbox', '#cmpbox2', '.cc-window', 'tb-banner-wrapper', '#cookiescript_injected', '#tarteaucitronRoot',
    '[id^="sp_message_container_"]', '.klaro',
  ];
  const what = '( (all|(all )?(optional|additional|analytics|non-?essential|unnecessary)))?( cookies)?';
  const words = new RegExp('^(' + [
    `(reject|decline|refuse|deny|disagree)${what}`, 'disagree and close', "i (do not|don't) (agree|accept)",
    '(accept |use |allow )(only )?(strictly )?(necessary|essential)( cookies)?( only)?',
    'only (strictly )?(necessary|essential)( cookies)?', '(strictly )?(necessary|essential)( cookies)? only',
    'continue without (accepting|agreeing)',
    'alle (cookies )?ablehnen', 'ablehnen', 'nur notwendige( cookies)?( akzeptieren| erlauben)?',
    'tout refuser', 'refuser( tout| les cookies)?', 'continuer sans accepter', 'rechazar( todas?| todo| cookies)?',
    'rifiuta( tutti| tutto)?', '(alles |alle cookies )?weigeren', 'odrzuć( wszystkie)?', '(recusar|rejeitar)( todos| tudo)?',
    'avvisa( alla)?', 'neka( alla)?', 'afvis( alle)?', 'avvis( alle)?', 'hylkää( kaikki)?',
  ].join('|') + ')$', 'i');
  const cookieWords = /\bcookies?\b|eväste|\bkakor\b|ciastecz|çerez|informasjonskaps/i;
  const cookieName = /cookie|gdpr|ccpa|consent/i;
  // A name like "cookie-banner" says it all, whatever language the box is in.
  const banner = '(banner|notice|consent|popup|modal|dialog|overlay|message|wall|bar)';
  const cookieBanner = new RegExp(`(cookies?|gdpr|ccpa)[-_]?${banner}|${banner}[-_]?(cookies?|gdpr|ccpa)`, 'i');
  // Anything to type or choose from means it's a real form, not a cookie pop-up.
  const formFields = 'input:not([type]), input[type="text"], input[type="email"], input[type="password"], ' +
    'input[type="tel"], input[type="number"], input[type="search"], input[type="file"], textarea, select';
  // A page where an app asks to use your account; "Deny" there is your choice.
  const accountAccess = /[?&](client_id|redirect_uri|response_type)=/.test(location.search);

  const visible = (el) => !!el && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
  const label = (el) => (el.innerText || el.value || '').replace(/\s+/g, ' ').trim();
  const saysReject = (el) => {
    if ((el.textContent || '').length > 200) return false;
    const text = label(el);
    return text.length <= 60 && words.test(text);
  };
  const leadsAway = (el) => {
    const link = el.closest('a[href]');
    return !!link && !/^(#|javascript:)/i.test(link.getAttribute('href').trim());
  };
  // The box's words without its links: a "Cookie policy" link in a page's
  // footer doesn't make the page a cookie pop-up.
  const ownWords = (box) => {
    const copy = box.cloneNode(true);
    for (const el of copy.querySelectorAll('a[href], script, style')) el.remove();
    return copy.textContent;
  };
  const isCookieBox = (box) => {
    const name = `${box.id} ${box.getAttribute('class') || ''} ${box.getAttribute('aria-label') || ''}`;
    if (box.textContent.length > 6000) return false;
    if (cookieBanner.test(name) && !/(has|no|with|show)[-_]cookie/i.test(name)) return true;
    if (!cookieName.test(name) && !/^(alert)?dialog$/.test(box.getAttribute('role') || '') && box.localName !== 'dialog' &&
        !/^(fixed|sticky)$/.test(getComputedStyle(box).position)) return false;
    return cookieWords.test(ownWords(box));
  };
  const inCookieBox = (button) => {
    let box = button.parentElement;
    for (let i = 0; box && i < 8 && box !== document.body && box !== document.documentElement; i++) {
      if (box.querySelector(formFields)) return false;
      if (isCookieBox(box)) return true;
      box = box.parentElement;
    }
    return false;
  };

  // The button that says reject, in a shadow root or one inside it.
  const nestedReject = (root) => {
    for (const el of root.querySelectorAll('*')) {
      if (el.matches('button, [role="button"]') && saysReject(el) && visible(el)) return el;
      const inner = el.shadowRoot && nestedReject(el.shadowRoot);
      if (inner) return inner;
    }
    return null;
  };

  const rejectButton = () => {
    for (const el of document.querySelectorAll(reject)) if (visible(el)) return el;
    for (const el of document.querySelectorAll(rejectIfItSaysSo)) if (visible(el) && saysReject(el)) return el;
    for (const host of document.querySelectorAll(shadowHosts)) {
      const el = host.shadowRoot && host.shadowRoot.querySelector(shadowReject);
      if (visible(el)) return el;
    }
    for (const host of document.querySelectorAll(nestedHosts)) {
      const el = host.shadowRoot && nestedReject(host.shadowRoot);
      if (el) return el;
    }
    if (accountAccess) return null;
    for (const el of document.querySelectorAll('button, [role="button"], input[type="button"], input[type="submit"]')) {
      if (saysReject(el) && visible(el) && !leadsAway(el) && inCookieBox(el)) return el;
    }
    return null;
  };

  let done = false, hidden = null, waiting = 0;
  const attempt = () => {
    waiting = 0;
    if (done) return;
    // A box this script has hidden can still be answered.
    if (hidden) hidden.disabled = true;
    const button = rejectButton();
    if (button) {
      done = true;
      button.click();
    }
    if (hidden) hidden.disabled = false;
  };
  const hide = () => {
    if (done || hidden) return;
    hidden = document.createElement('style');
    hidden.textContent = boxes.join(',') + '{display:none!important}' +
      'html.ot-sdk-overflow-hidden,body.ot-sdk-overflow-hidden,html.didomi-popup-open,body.didomi-popup-open,' +
      'body.qc-cmp-ui-showing,html.sp-message-open,body.cmpbox-overflow{overflow:auto!important;position:static!important}' +
      // On its own: an older web view that doesn't know :has skips the whole rule.
      'body:has(tb-banner-wrapper){overflow:auto!important}';
    (document.head || document.documentElement).appendChild(hidden);
  };

  const start = () => {
    attempt();
    // Busy pages change all the time, so look at most four times a second.
    const observer = new MutationObserver(() => {
      if (done) observer.disconnect();
      else if (!waiting) waiting = setTimeout(attempt, 250);
    });
    observer.observe(document.documentElement, { childList: true, subtree: true });
    // Pop-ups that were in the page all along and are only now shown.
    // The observer doesn't see inside shadow roots, so look a few more times.
    for (const wait of [1000, 4000, 6000, 8000]) setTimeout(attempt, wait);
    setTimeout(() => { attempt(); hide(); }, 2500);
    // After 10 seconds, stop looking.
    setTimeout(() => { attempt(); observer.disconnect(); done = true; }, 10000);
  };

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, { once: true });
  else start();
})();
