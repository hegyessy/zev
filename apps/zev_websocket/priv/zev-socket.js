// @ts-self-types="./zev-socket.d.ts"
// Ze'ev v1. Keep the transport ID separate from application operation keys.
const encoder = new TextEncoder();
const wait = (n) => Math.min(10000, 200 * 2 ** n) * (0.5 + Math.random() / 2);
const rejected = (error) => ({ ok: false, error });
const unknown = () => ({ ok: null });
const reserved = ['id', 'slot', 'seen', 'topic', 'token'];

// Snapshot caller data before adding transport fields. This also strips
// user prototypes and prevents a toJSON hook replacing the wire envelope.
function fields(value) {
  let data;
  try {
    data = JSON.parse(JSON.stringify(value));
  } catch {
    throw TypeError('Invalid fields');
  }
  if (
    !data || typeof data !== 'object' || Array.isArray(data) ||
    reserved.some((key) => Object.hasOwn(data, key))
  ) throw TypeError('Invalid fields');
  return data;
}

export function connect(url, options = {}) {
  const { token, check, onStatus, retries = 5 } = options;
  if (!Number.isInteger(retries) || retries < 0 || retries > 12) throw RangeError('Invalid retries');
  const members = new Set();
  const slots = new Map();
  let socket, credential, timer, stable;
  let epoch = 0, counter = 0, attempts = 0, stopped = false;
  let sent = [];
  const next = () => {
    if (counter >= Number.MAX_SAFE_INTEGER) throw RangeError('ID space exhausted');
    return ++counter;
  };
  function report(fn, ...args) {
    // Observers cannot interrupt transport cleanup.
    if (fn) {
      Promise.resolve().then(() => fn(...args)).catch(() => {
        console.error('Ze’ev socket status observer failed');
      });
    }
  }
  function write(frame) {
    const body = JSON.stringify(frame);
    if (encoder.encode(body).length > 4096) return 'too_large';
    const now = performance.now();
    sent = sent.filter((t) => now - t < 1000);
    if (socket?.readyState !== 1) return 'offline';
    if (sent.length >= 256 || socket.bufferedAmount > 65536) return 'busy';
    try {
      socket.send(body);
      sent.push(now);
    } catch {
      return 'offline';
    }
  }

  // Every membership generation owns its pending commands, callback chain
  // and timers. A late reply or callback must never acknowledge a new slot.
  function reset(m) {
    clearTimeout(m.timer);
    clearTimeout(m.stable);
    clearTimeout(m.applyTimer);
    slots.delete(m.slot);
    m.slot = undefined;
    m.ready = false;
    m.joining = undefined;
    for (const { resolve, timer } of m.pending.values()) {
      clearTimeout(timer);
      resolve(unknown());
    }
    m.pending.clear();
    m.controller?.abort();
  }
  function remove(m, reason) {
    if (!members.delete(m)) return;
    reset(m);
    report(m.status, 'closed', reason);
    if (!members.size) close();
  }
  function recover(m, reason, leave = false) {
    if (leave && write({ slot: m.slot, id: next(), op: 'leave' })) {
      disconnect(1006);
      return;
    }
    reset(m);
    if (stopped || !members.has(m)) return;
    if (m.attempts >= retries) return remove(m, reason);
    report(m.status, 'retrying', reason);
    m.timer = setTimeout(() => subscribe(m), wait(m.attempts++));
  }
  function subscribe(m) {
    if (!members.has(m) || m.slot || socket?.readyState !== 1) return;
    const slot = String(next());
    const id = next();
    m.slot = slot;
    slots.set(slot, m);
    m.controller = new AbortController();
    m.chain = Promise.resolve();
    m.joining = id;
    const error = write({ ...m.params, id, slot, op: 'join', topic: m.topic, token: credential });
    if (error === 'too_large') return remove(m, error);
    if (error) return recover(m, error);
    m.timer = setTimeout(() => disconnect(1006), 8000);
  }
  function apply(m, state, seq) {
    const slot = m.slot;
    const signal = m.controller.signal;
    m.chain = m.chain.then(async () => {
      if (signal.aborted) return;
      // Bound a hung initial render too. The server's credit deadline only
      // applies to pushes. Never release credit for a failed render.
      m.applyTimer = setTimeout(() => recover(m, 'state_timeout', true), 10000);
      await m.onState(state, signal);
      if (signal.aborted) return;
      clearTimeout(m.applyTimer);
      if (seq !== undefined) {
        if (write({ slot, seen: seq })) disconnect(1006);
      } else {
        m.ready = true;
        m.stable = setTimeout(() => m.attempts = 0, 30000);
        report(m.status, 'ready');
      }
    }).catch(() => {
      if (!signal.aborted) recover(m, 'state_failed', true);
    });
  }
  function receive(event) {
    let f;
    try {
      f = JSON.parse(event.data);
    } catch {
      return close(1007);
    }
    const m = slots.get(f?.slot);
    if (!m) return;
    if (m.cancelled) {
      if (f.ended === true) return remove(m, 'left');
      if (f.id === m.joining) finishLeave(m, f.ok === true);
      return;
    }
    if (f.ended === true) return recover(m, 'ended');
    if (Number.isSafeInteger(f.seq) && f.seq > 0 && !m.joining && f.topic === m.topic) {
      return apply(m, f.state, f.seq);
    }
    if (!Number.isSafeInteger(f.id) || typeof f.ok !== 'boolean') return close(4400);
    if (m.joining === f.id) {
      clearTimeout(m.timer);
      m.joining = undefined;
      if (f.ok) return apply(m, f.state);
      if (f.error === 'unavailable') return recover(m, f.error);
      return remove(m, f.error);
    }
    const request = m.pending.get(f.id);
    if (!request) return;
    clearTimeout(request.timer);
    m.pending.delete(f.id);
    const { slot: _slot, id: _id, ...reply } = f;
    request.resolve(!f.ok && f.error === 'unavailable' ? unknown() : reply);
  }
  function send(m, data) {
    if (!m.ready || socket?.readyState !== 1) return Promise.resolve(rejected('not_ready'));
    let frame;
    try {
      frame = fields(data);
    } catch {
      return Promise.resolve(rejected('invalid'));
    }
    if (!m.ready || socket?.readyState !== 1) return Promise.resolve(rejected('not_ready'));
    if (!frame.op || typeof frame.op !== 'string' || ['join', 'leave'].includes(frame.op)) {
      return Promise.resolve(rejected('invalid'));
    }
    let total = 0;
    for (const peer of members) total += peer.pending.size + Number(!!peer.joining);
    if (total >= 16 || m.pending.size >= 8) return Promise.resolve(rejected('busy'));
    const id = next();
    const error = write({ ...frame, id, slot: m.slot });
    if (error) return Promise.resolve(rejected(error));
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        m.pending.delete(id);
        resolve(unknown());
        recover(m, 'timeout', true);
      }, 8000);
      m.pending.set(id, { resolve, timer });
    });
  }
  function finishLeave(m, joined) {
    const missed = joined && write({ id: next(), slot: m.slot, op: 'leave' });
    remove(m, 'left');
    if (missed && !stopped) disconnect(1006);
  }
  function join(topic, params, { onState, onStatus: status }) {
    if (stopped || members.size >= 8) throw Error('Connection unavailable');
    const values = fields(params);
    if (
      typeof topic !== 'string' || !topic || Object.hasOwn(values, 'op') ||
      typeof onState !== 'function'
    ) throw TypeError('Invalid join');
    const m = { topic, params: values, onState, status, attempts: 0, pending: new Map() };
    members.add(m);
    if (members.size === 1) void open();
    else subscribe(m);
    return {
      send: (data) => send(m, data),
      leave() {
        if (stopped || !members.has(m) || m.cancelled) return;
        // v1 rejects leave while joining. Keep the slot reserved until
        // the reply, but discard the snapshot and never rejoin it.
        m.cancelled = true;
        if ([...members].every((peer) => peer.cancelled)) return close();
        if (!m.joining) finishLeave(m, !!m.slot);
      },
    };
  }
  function detach() {
    epoch++;
    clearTimeout(timer);
    clearTimeout(stable);
    const ws = socket;
    socket = credential = undefined;
    if (ws) {
      ws.onopen = ws.onclose = ws.onmessage = null;
      ws.close();
    }
  }
  function close(reason = 1000) {
    if (stopped) return;
    stopped = true;
    detach();
    for (const m of members) remove(m, reason);
    report(onStatus, 'closed', reason);
  }
  function disconnect(code) {
    if (stopped) return;
    const retry = [1001, 1005, 1006, 1011, 1012, 1013, 4408, 4429].includes(code) ||
      (code === 4401 && !!check);
    if (!retry || attempts >= retries) return close(code);
    detach();
    for (const m of members) {
      if (m.cancelled) remove(m, 'left');
      else reset(m);
    }
    if (stopped) return;
    report(onStatus, 'retrying', code);
    const delay = wait(attempts++);
    timer = setTimeout(() => open(code), code === 4429 ? 10000 + delay : delay);
  }
  async function open(code) {
    const generation = ++epoch;
    timer = setTimeout(() => disconnect(code ?? 1006), 10000);
    try {
      if (code && check) {
        const allowed = await check(code);
        if (epoch !== generation) return;
        if (allowed !== true) return close(4401);
      }
      const fresh = token ? await token() : undefined;
      if (epoch !== generation) return;
      if (token && (typeof fresh !== 'string' || !fresh)) return close(4401);
      credential = fresh;
    } catch {
      if (epoch === generation) disconnect(code ?? 1006);
      return;
    }
    try {
      socket = new WebSocket(url);
    } catch {
      return close(4400);
    }
    socket.onmessage = receive;
    socket.onclose = (e) => disconnect(e.code);
    socket.onopen = () => {
      clearTimeout(timer);
      sent = [];
      stable = setTimeout(() => attempts = 0, 30000);
      report(onStatus, 'open');
      for (const m of members) subscribe(m);
    };
  }
  return { join, close: () => close() };
}
