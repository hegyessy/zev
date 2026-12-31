// Keep one agent's first credit until after a role downgrade and a regrant.
import { assert, assertEquals } from '@std/assert';
import { connect, type Json } from '../channels/client.ts';
import { drained, lab, log, until } from './lab.ts';

const [strategy = 'both'] = Deno.args;
assert(['base', 'cache', 'group', 'both'].includes(strategy));
await lab('local-desk', async (host) => {
  const start = await host.status();
  const join = async (id: number, autoSeen = true) => {
    const client = await connect(host, { autoSeen });
    const reply = await client.request({ op: 'join', topic: 'desk', token: host.token(id) });
    assert(reply.ok);
    return { client, state: reply.state };
  };
  const writer = await join(1);
  const stalled = await join(2, false);
  const customer = await join(8);
  const neighbor = await join(9);
  const west = await join(4);
  const initial = {
    workspace: 'east',
    version: 0,
    tickets: Array.from({ length: 8 }, (_, i) => ({ ticket: 2 * i + 1, reply: '' })),
  };
  assertEquals(customer.state, initial);
  const note = { op: 'note', ticket: 1, text: 'agent-only' };
  const reply = { op: 'reply', ticket: 1, text: 'customer-visible' };
  const denied = await customer.client.request(note);
  assertEquals(denied, { id: 2, ok: false, error: 'forbidden' });
  const forged = await writer.client.request({ ...reply, workspace: 'west' });
  assertEquals(forged, { id: 2, ok: false, error: 'invalid' });
  const spoof = await connect(host);
  const fake = await spoof.request({ op: 'join', topic: 'desk', token: host.token(8), role: 'agent' });
  assertEquals(fake, { id: 1, ok: false, error: 'invalid' });
  spoof.close();

  async function update(command: Json) {
    assert((await writer.client.request(command)).ok);
    return (await writer.client.next()).state;
  }
  const agentView = await update(note);
  assertEquals(agentView.tickets[0].note, note.text);
  const first = await stalled.client.next();
  assertEquals(first.state, agentView);
  await host.command({ desk: 'downgrade', user: 2 });
  const reduced = await join(2);
  assertEquals(reduced.state, initial);
  await update(reply);
  const expected = structuredClone(initial);
  expected.version = 1;
  expected.tickets[0].reply = reply.text;
  for (const t of [customer, reduced]) assertEquals((await t.client.next()).state, expected);
  await update({ ...note, text: 'never on the old membership' });
  await host.command({ desk: 'restore', user: 2 });
  stalled.client.send({ seen: first.seq });

  const closed = async (tab: typeof customer) => {
    await until(() => tab.client.ws.readyState === WebSocket.CLOSED, 'revoked socket');
    assertEquals((await tab.client.closed).code, 1008);
    assertEquals(tab.client.inbox, []);
  };
  await closed(stalled);
  await closed(reduced);
  await host.command({ desk: 'revoke', user: 8 });
  await closed(customer);
  const retry = await connect(host);
  assertEquals(await retry.request({ op: 'join', topic: 'desk', token: host.token(8) }), {
    id: 1,
    ok: false,
    error: 'forbidden',
  });
  retry.close();
  const fresh = await join(2);
  assertEquals(fresh.state.version, 3);
  assertEquals(fresh.state.tickets[0].note, 'never on the old membership');
  for (const t of [fresh, writer, neighbor, west]) {
    t.client.close();
    await t.client.closed;
    assertEquals(t.client.inbox, []);
  }
  await drained(host, start.subscribers);
  log({
    case: 'desk faults',
    strategy,
    agent_version: fresh.state.version,
    customer_version: expected.version,
    revoked: 3,
  });
}, strategy);
