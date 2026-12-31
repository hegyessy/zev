(() => {
  const script = document.currentScript;
  if (!script || window.__zevReload) return;
  window.__zevReload = true;
  const endpoint = new URL(script.dataset.versionUrl, location.origin);
  const version = script.dataset.version;
  let dirty = script.dataset.auto !== 'true';
  let pending = false;
  let stopped = false;
  let source;
  let timer;
  let request;
  let missingSince;

  const markDirty = (event) => {
    if (event.target instanceof Element &&
        event.target.closest('input, textarea, select, [contenteditable]')) dirty = true;
  };
  document.addEventListener('input', markDirty, true);
  document.addEventListener('change', markDirty, true);
  document.addEventListener('submit', () => { dirty = true; }, true);

  function reload() {
    stop();
    // POST-rendered validation pages must never be automatically resubmitted.
    if (script.dataset.auto === 'true') location.reload();
    else location.assign(location.pathname + location.search);
  }

  function updateReady() {
    if (!dirty) { reload(); return; }
    if (pending) return;
    pending = true;
    const notice = document.createElement('div');
    notice.id = 'zev-reload-notice';
    notice.setAttribute('role', 'status');
    notice.append('An update is ready. Your input has been kept. ');
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = 'Reload page';
    button.addEventListener('click', reload);
    notice.append(button);
    document.body.prepend(notice);
  }

  function stop() {
    stopped = true;
    source?.close();
    source = undefined;
    clearTimeout(timer);
    request?.abort();
    request = undefined;
  }
  function schedule(check) {
    clearTimeout(timer);
    if (!stopped) timer = setTimeout(check, 1000);
  }
  // Polling and endpoint discovery share cancellation and timeout behaviour.
  // A reply from a page's previous lifetime must not refresh its restored page.
  async function check(url, type, read, apply, retry) {
    if (stopped || request) return;
    const current = new AbortController();
    request = current;
    const timeout = setTimeout(() => current.abort(), 4000);
    try {
      const response = await fetch(url, {
        cache: 'no-store', credentials: 'same-origin', redirect: 'error', signal: current.signal
      });
      const value = response.ok && response.headers.get('content-type')?.includes(type)
        ? await read(response) : undefined;
      if (!stopped && request === current) apply(response, value);
    } catch (_) {
      // The runtime may still be restarting.
    } finally {
      clearTimeout(timeout);
      if (request === current) {
        request = undefined;
        retry();
      }
    }
  }
  function poll() {
    return check(endpoint, 'application/json', response => response.json(), (response, current) => {
      if (response.status === 404) stop();
      else if (typeof current?.version === 'string' && current.version !== version) updateReady();
    }, () => schedule(poll));
  }
  // A restarted watcher has a different random endpoint. Discover its current
  // script from a safe GET, preserving dirty/POST state in this document.
  function recover() {
    return check(location.pathname + location.search, 'text/html', response => response.text(), (_, html) => {
      if (html === undefined) return;
      const page = new DOMParser().parseFromString(html, 'text/html');
      const current = page.querySelector('script[data-events-url][data-version]');
      if (!current) {
        // The app may accept requests briefly before its watcher restarts.
        missingSince ??= Date.now();
        if (Date.now() - missingSince > 30000) stop();
        return;
      }
      missingSince = undefined;
      if (current.dataset.version !== version) updateReady();
      const next = new URL(current.dataset.eventsUrl, location.origin);
      if (!stopped && next.origin === location.origin && next.href !== source.url) connect(next);
    }, () => { if (source.readyState !== EventSource.OPEN) schedule(recover); });
  }
  function connect(url) {
    source?.close();
    clearTimeout(timer);
    const connection = new EventSource(url);
    source = connection;
    connection.addEventListener('reload', event => {
      if (!stopped && source === connection && event.data !== version) updateReady();
    });
    connection.onopen = () => { if (source === connection) clearTimeout(timer); };
    connection.onerror = () => { if (source === connection) schedule(recover); };
  }
  function start() {
    stopped = false;
    missingSince = undefined;
    if (script.dataset.transport === 'sse' && typeof EventSource !== 'undefined') {
      connect(new URL(script.dataset.eventsUrl, location.origin));
    } else schedule(poll);
  }
  window.addEventListener('pagehide', stop);
  window.addEventListener('pageshow', event => { if (event.persisted) start(); });
  start();
})();
