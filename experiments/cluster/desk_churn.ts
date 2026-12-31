// Exercise permission changes while the old memberships have no send credit.
import { assert, assertEquals } from '@std/assert';
import { connect } from '../channels/client.ts';
import { batch, drained, lab, log, now, round, until } from './lab.ts';

await lab('local-desk', async (host) => {
  const start = await host.status();
  const open = async (id: number) => {
    const client = await connect(host, { autoSeen: false });
    const result = await client.request({ op: 'join', topic: 'desk', token: host.token(id) });
    return { id, client, result };
  };
  const tabs = await batch(1000, (i) => open(i + 1));
  for (const tab of tabs) assert(tab.result.ok && tab.result.state.version === 0);
  const agents = tabs.filter((t) => t.id <= 6 || (t.id - 7) % 3 === 0);
  const changed = agents.slice(6, 134);
  const edit = async (op: string, text: string) => {
    for (const writer of [tabs[0], tabs[3]]) {
      assert((await writer.client.request({ op, ticket: 1, text })).ok);
    }
  };
  await edit('note', 'before');
  const first = await Promise.all(agents.map((t) => t.client.next()));
  for (const frame of first) assertEquals(frame.state.tickets[0].note, 'before');
  // Alternate pairs so both workspaces exercise each permission change.
  const revoked = (index: number) => index % 4 < 2;
  const began = now();
  for (const [i, t] of changed.entries()) {
    await host.command({ desk: revoked(i) ? 'revoke' : 'downgrade', user: t.id });
  }
  const grants_ms = round(now() - began);
  await edit('note', 'after');
  const resume = now();
  for (const [i, t] of agents.entries()) t.client.send({ seen: first[i].seq });
  await until(
    () => changed.every((t) => t.client.ws.readyState === WebSocket.CLOSED),
    'all old memberships close',
  );
  const close_ms = round(now() - resume);
  for (const t of changed) {
    assertEquals((await t.client.closed).code, 1008);
    assertEquals(t.client.inbox, []);
  }
  const fresh = await batch(changed.length, (i) => open(changed[i].id));
  for (const [i, t] of fresh.entries()) {
    if (revoked(i)) {
      assertEquals(t.result, { ok: false, id: 1, error: 'forbidden' });
      t.client.close();
      continue;
    }
    const workspace = (t.id - 7) % 6 === 0 ? 'east' : 'west';
    assertEquals(t.result.state, {
      workspace,
      version: 0,
      tickets: Array.from({ length: 8 }, (_, j) => ({ ticket: 2 * j + 1, reply: '' })),
    });
  }
  await edit('reply', 'public');
  for (const t of fresh.filter((t) => t.result.ok)) {
    const next = await t.client.next();
    const expected = structuredClone(t.result.state);
    expected.version = 1;
    expected.tickets[0].reply = 'public';
    assertEquals(next.state, expected);
  }
  const customers = tabs.filter((t) => !agents.includes(t));
  await until(
    () => customers.every((t) => t.result.state.tickets[0].ticket !== 1 || t.client.inbox.length > 0),
    'visible replies',
  );
  const all = [...tabs, ...fresh];
  for (const t of all) t.client.close();
  await Promise.all(all.map((t) => t.client.closed));
  // Original customers can see only the reply to their own account.
  for (const t of customers) {
    const visible = t.result.state.tickets[0].ticket === 1;
    assertEquals(t.client.inbox.length, visible ? 1 : 0);
    if (visible) {
      const expected = structuredClone(t.result.state);
      expected.version = 1;
      expected.tickets[0].reply = 'public';
      assertEquals(t.client.inbox[0].state, expected);
    }
  }
  await drained(host, start.subscribers);
  log({ case: 'desk churn', clients: tabs.length, downgraded: 64, revoked: 64, grants_ms, close_ms });
});
