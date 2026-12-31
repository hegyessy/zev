// Record synthetic inbox frames once so each isolated browser sees the same edits.
import { assert, assertEquals } from '@std/assert';
import { livePage } from '../../tools/browser/live.ts';
import { isolated, origin, start } from '../commons/lab.ts';

const edits = Number(Deno.args[0] ?? 1000);
assert(edits === 1000 || edits === 3000);
await isolated(async (dir) => {
  const server = await start(dir);
  try {
    const reader = await (await livePage(origin + '/inbox')).stream('main');
    let buffer = '';
    const frame = async () => {
      while (true) {
        const end = buffer.indexOf('\n');
        if (end === -1) {
          const { value, done } = await reader.read();
          assert(!done);
          buffer += value;
          continue;
        }
        const line = buffer.slice(0, end);
        buffer = buffer.slice(end + 1);
        if (!line.startsWith('data:')) continue;
        const record = JSON.parse(line.slice(5));
        const view = record.regions.main;
        assert(!view.failed && !view.ended);
        console.log(JSON.stringify({ ...record, connection: 'replay' }));
        if (!view.pending) return;
      }
    };
    try {
      await frame();
      let added = 0;
      for (let i = 0; i < edits; i++) {
        const j = i % 40;
        const op = ['update ' + (j + 2), 'move ' + (110 - j), 'add', 'delete ' + added][j % 4];
        const result = await server.command('inbox ' + op);
        assertEquals(result.version, i + 2);
        if (op === 'add') added = result.id;
        await frame();
      }
    } finally {
      await reader.cancel();
    }
  } finally {
    await server.stop();
  }
});
