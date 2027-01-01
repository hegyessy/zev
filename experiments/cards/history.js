(() => {
  const root = document.querySelector('[data-zev-region="browse"]');
  const selection = document.querySelector('#selection');
  const status = document.querySelector('#route-status');
  const current = () => location.pathname + location.search + location.hash;
  const valid = (path) => /^\/board(?:\?filter=(open|done)|\?card=[1-8])?$/.test(path);
  const connected = () => root.dataset.zevState === 'connected';
  // Leave the ordinary server-rendered page alone until Live connects.
  if (!root || !valid(current())) return;
  let active = false;
  let stamp = '';
  let entry;
  let pending;
  const places = new Map();

  function place() {
    const focus = document.activeElement;
    return { y: scrollY, link: focus.getAttribute('href'), memo: focus.id === 'message' };
  }
  function remember() {
    if (!entry || pending) return;
    places.delete(entry);
    places.set(entry, place());
    if (places.size > 32) places.delete(places.keys().next().value);
  }

  function show() {
    const result = root.querySelector('#result');
    if (!connected() || !result) return;
    // Revocation must clear previously displayed data even during a pending read.
    if (result.dataset.stamp !== stamp && result.dataset.denied !== 'true') return;
    const focused = selection.contains(document.activeElement)
      ? document.activeElement.getAttribute('href')
      : null;
    selection.replaceChildren(...Array.from(result.childNodes, (child) => child.cloneNode(true)));
    const heading = selection.querySelector('h1');
    document.title = heading.textContent + ' · Trail crew';
    status.textContent = '';
    const link = (path) =>
      Array.from(selection.querySelectorAll('a')).find((a) => a.getAttribute('href') === path);
    if (pending) {
      // A slow read must not steal focus after the user starts editing.
      if (document.activeElement.closest('#memo') && !pending.memo) {
        pending = null;
        return;
      }
      const target = pending.memo ? document.querySelector('#message') : link(pending.link);
      (target || heading).focus({ preventScroll: true });
      scrollTo(0, pending.y);
      pending = null;
    } else if (focused) {
      (link(focused) || heading).focus({ preventScroll: true });
    }
  }

  function read(place) {
    pending = place;
    stamp = crypto.randomUUID();
    status.textContent = 'Opening selection…';
    if (!connected()) {
      offline();
      return;
    }
    // Only a read goes through change recovery. Never submit the memo.
    const field = root.querySelector('#target');
    field.value = stamp + current();
    field.dispatchEvent(new Event('input', { bubbles: true }));
  }

  root.addEventListener('zev:updated', show);
  root.addEventListener('zev:connected', () => {
    if (!active) {
      active = true;
      history.scrollRestoration = 'manual';
      entry = history.state?.trail || crypto.randomUUID();
      history.replaceState({ trail: entry }, '', current());
      show();
    } else {
      read(pending || place());
    }
  });
  function offline() {
    if (!pending) {
      remember();
      pending = places.get(entry);
    }
    status.textContent = 'Connection interrupted. ';
    const reload = document.createElement('a');
    reload.href = current();
    reload.textContent = 'Reload this page';
    status.append(reload);
    selection.replaceChildren();
  }
  new MutationObserver(() => {
    if (active && !connected()) offline();
  }).observe(root, { attributes: true, attributeFilter: ['data-zev-state'] });

  selection.addEventListener('click', (event) => {
    const anchor = event.target.closest('a[data-route]');
    if (
      !anchor || event.defaultPrevented || event.button || event.metaKey || event.ctrlKey ||
      event.shiftKey || event.altKey || anchor.target || anchor.hasAttribute('download')
    ) return;
    const path = anchor.getAttribute('href');
    if (!valid(path) || anchor.origin !== location.origin) {
      event.preventDefault();
      status.textContent = 'Unknown destination.';
      return;
    }
    if (!active || !connected()) return;
    event.preventDefault();
    remember();
    const push = anchor.dataset.route === 'push' && path !== current();
    if (push) entry = crypto.randomUUID();
    if (push) history.pushState({ trail: entry }, '', path);
    else history.replaceState({ trail: entry }, '', path);
    read({ y: 0 });
  });

  addEventListener('popstate', (event) => {
    if (!active) return;
    if (!valid(current()) || !event.state?.trail) {
      location.reload();
      return;
    }
    remember();
    entry = event.state.trail;
    read(places.get(entry) || { y: 0 });
  });
})();
