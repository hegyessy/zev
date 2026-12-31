import { assertEquals, assertStrictEquals, assertThrows } from '@std/assert';
import { Room } from './room.ts';

Deno.test('cursor changes use tab identity, preserving other users and sorted positions', () => {
  const room = new Room();
  const { users } = room.apply({ v: 7, full: [['b', 2, 'Bo', 0], ['a', 1, 'Ana', 4], ['c', 1, 'Ana', 4]] });
  const after = room.apply({ base: 7, v: 9, move: [['a', 12], ['c', 5]] });
  assertStrictEquals(after.users, users);
  assertEquals(after, {
    tabs: 3,
    users: [
      { id: 1, name: 'Ana', tabs: 2, cursors: [5, 12] },
      { id: 2, name: 'Bo', tabs: 1, cursors: [0] },
    ],
  });
  room.apply({ base: 9, v: 10, move: [['a', 1]] });
  const changed = room.apply({ base: 10, v: 11, del: ['c', 'b'], add: [['d', 1, 'Ana', 2]] });
  assertEquals(changed, { tabs: 2, users: [{ id: 1, name: 'Ana', tabs: 2, cursors: [1, 2] }] });
});

Deno.test('a fresh snapshot replaces a stale view and a gap requires rejoining', () => {
  const room = new Room();
  assertThrows(() => room.apply({ base: 0, v: 1 }), Error, 'rejoin required');
  room.apply({ v: 0, full: [['t', 1, 'A', 0]] });
  assertEquals(room.apply({ base: 0, v: 0 }).tabs, 1);
  assertEquals(room.apply({ v: 12, full: [] }), { tabs: 0, users: [] });
  assertThrows(() => room.apply({ base: 11, v: 13, add: [['x', 1, 'A', 0]] }), Error, 'rejoin required');
  assertThrows(() => room.apply({ v: 11, full: [] }), Error, 'rejoin required');
  assertThrows(() => room.apply({ base: 12, v: 13, move: [['t', 3]] }), Error, 'rejoin required');
});
