(() => {
  const root = document.querySelector('[data-zev-region="main"]');
  const file = document.querySelector('#file');
  const send = document.querySelector('#send');
  const cancel = document.querySelector('#cancel');
  const meter = document.querySelector('#meter');
  const say = (text) => document.querySelector('#feedback').textContent = text;
  let job;
  function key() {
    const card = root.querySelector('#card');
    return root.dataset.zevState === 'connected' &&
      card?.dataset.open === 'true' && card.dataset.key;
  }
  function refresh() {
    const enabled = !!key();
    file.disabled = !!job || !enabled;
    send.disabled = file.disabled || !file.files.length;
    cancel.disabled = !job || job.final || job.stopped;
    if (!enabled) file.value = '';
    if (job && key() !== job.key) {
      stop('Editing interrupted. Check the card before trying again.');
    }
  }
  function discard(run) {
    if (run.id && !run.accepted) return run.cleanup ??= post(run, 'cancel').catch(() => {});
  }
  function stop(reason) {
    if (!job || job.stopped) return;
    job.stopped = true;
    job.controller.abort();
    discard(job);
    cancel.disabled = true;
    say(
      job.final ? 'Result unknown. Check the card before trying again.' : reason,
    );
  }
  cancel.onclick = () => stop('Upload cancelled. Choose the file again to retry.');
  file.onchange = () => {
    meter.value = 0;
    say(file.files.length ? 'Ready to attach.' : 'Choose a file to begin.');
    refresh();
  };
  new MutationObserver(refresh).observe(root, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeFilter: ['data-zev-state', 'data-key', 'data-open'],
  });
  addEventListener('pagehide', () => {
    stop('Transfer interrupted.');
    file.value = '';
  });

  async function post(run, action, bytes = 0, body) {
    const timeout = AbortSignal.timeout(5000);
    const response = await fetch('/upload', {
      method: 'POST',
      mode: 'same-origin',
      redirect: 'error',
      body,
      // Learn the server ID even if the user cancels during admission.
      signal: action === 'start' || action === 'cancel'
        ? timeout
        : AbortSignal.any([timeout, run.controller.signal]),
      headers: {
        'x-csrf-token': root.dataset.zevCsrf,
        'x-card': run.key,
        'x-kind': run.kind,
        'x-transfer': run.id || '',
        'x-action': action,
        'x-bytes': String(bytes),
      },
    });
    if (!response.ok) throw response.status;
    return await response.json();
  }

  send.onclick = async () => {
    const source = file.files[0];
    if (!source || job || !key()) return;
    file.value = '';
    const kind = source.name.toLowerCase().match(/\.(txt|pdf|jpg|jpeg|png)$/)?.[1].replace('jpeg', 'jpg');
    if (!kind || !source.size || source.size > Number(file.dataset.mib) * 1048576) {
      say('Choose a nonempty supported file within the size limit.');
      refresh();
      file.focus();
      return;
    }
    const run = job = { kind, key: key(), controller: new AbortController() };
    refresh();
    cancel.focus();
    say('Starting upload…');
    try {
      const start = await post(run, 'start', source.size);
      run.id = start.id;
      let offset = 0;
      while (offset < source.size && !run.stopped) {
        const chunk = source.slice(offset, offset + start.chunk);
        const { received } = await post(run, 'chunk', offset, chunk);
        if (run.stopped) return;
        if (received !== offset + chunk.size) throw Error('Unexpected offset');
        offset = received;
        meter.value = 100 * offset / source.size;
        say(Math.floor(meter.value) + '% received');
      }
      if (run.stopped) return;
      run.final = true;
      refresh();
      if (run.stopped) return;
      say('100% received. Checking the file…');
      const { version } = await post(run, 'finish');
      run.accepted = true;
      if (!run.stopped) say('File attached · v' + version);
    } catch (status) {
      if (!run.stopped) {
        const reason = {
          403: 'Editing is no longer allowed.',
          429: 'Upload capacity is busy. Try again.',
          422: 'File rejected or expired. Check the format and try again.',
        }[status];
        say(
          reason ||
            (run.final
              ? 'Result unknown. Check the card before trying again.'
              : 'Upload interrupted. Choose the file again to retry.'),
        );
      }
    } finally {
      await discard(run);
      job = undefined;
      refresh();
      if (document.activeElement === document.body) file.focus();
    }
  };
  // Versioned reads cannot mix bytes from two attachments.
  let downloading = false;
  root.addEventListener('click', async (event) => {
    const button = event.target.closest('#download');
    if (!button || downloading) return;
    downloading = true;
    const { download, size, kind } = button.dataset;
    const parts = [];
    try {
      let offset = 0;
      while (offset < Number(size)) {
        const response = await fetch('/note', {
          mode: 'same-origin',
          redirect: 'error',
          signal: AbortSignal.timeout(5000),
          headers: { 'x-download': download, 'x-bytes': String(offset) },
        });
        if (!response.ok) throw Error('Changed');
        const part = await response.blob();
        if (!part.size || offset + part.size > Number(size)) throw Error('Incomplete');
        parts.push(part);
        offset += part.size;
      }
      const link = document.createElement('a');
      link.download = 'field-notes.' + kind;
      link.href = URL.createObjectURL(new Blob(parts, { type: 'application/octet-stream' }));
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 30000);
    } catch {
      say('Download interrupted. Check the current version and try again.');
    } finally {
      downloading = false;
    }
  });
  refresh();
})();
