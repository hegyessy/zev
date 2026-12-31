// Only change the address after Live confirms the choice. On reconnect
// Live mounts from the original endpoint, so reapply the selected filter.
(() => {
  const root = document.querySelector('[data-zev-live]');
  root.addEventListener('zev:updated', () => {
    if (root.dataset.zevState !== 'connected') return;
    const path = root.querySelector('#feeds [aria-pressed="true"]')?.value;
    if (path && path !== location.pathname) history.replaceState(history.state, '', path);
  });
  root.addEventListener('zev:connected', () => {
    const selected = [...root.querySelectorAll('#feeds button')].find((b) => b.value === location.pathname);
    if (selected?.getAttribute('aria-pressed') === 'false') selected.form.requestSubmit(selected);
  });
})();
