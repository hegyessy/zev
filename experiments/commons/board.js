// Keep one stable input through peer changes and remounts. Clear it only
// when this tab's create succeeds and nobody has typed again since submit.
(() => {
  const root = document.querySelector('[data-zev-live]');
  let pending;
  root.addEventListener('submit', (event) => {
    if (event.target.id === 'new-card' && root.getAttribute('aria-busy') !== 'true') {
      pending = event.target.dataset.created;
    }
  }, true);
  root.addEventListener('input', (event) => {
    if (event.target.id === 'title') pending = undefined;
  });
  root.addEventListener('zev:updated', () => {
    const form = root.querySelector('#new-card');
    if (!form || pending === undefined || pending === form.dataset.created) return;
    pending = undefined;
    if (form.dataset.created === '0') return;
    const input = form.querySelector('#title');
    input.value = '';
    input.dispatchEvent(new Event('input', { bubbles: true }));
  });
})();
