import { assert, assertEquals } from '@std/assert';
import { sleep } from '../../tools/browser/harness.ts';
export { assert, assertEquals, sleep };
export const base = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4598');
export async function start() {
  const server = new Deno.Command('escript', {
    cwd: new URL('../../', import.meta.url),
    args: ['experiments/cards/run'],
    stdin: 'piped',
    stdout: 'piped',
    env: { PORT: new URL(base).port },
  }).spawn();
  const input = server.stdin.getWriter();
  const output = server.stdout.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = '';
  async function line(prefix: string) {
    while (true) {
      const i = buffer.indexOf('\n');
      if (i < 0) {
        const { done, value } = await output.read();
        if (done) throw Error('Server stopped');
        buffer += value;
        continue;
      }
      const text = buffer.slice(0, i);
      buffer = buffer.slice(i + 1);
      if (text.startsWith(prefix)) return text.slice(prefix.length);
    }
  }
  await line('Open ');
  async function command(op: string) {
    await input.write(new TextEncoder().encode(op + '\n'));
    return JSON.parse(await line('RESULT '));
  }
  async function until(fields: Record<string, number>) {
    for (let i = 0; i < 120; i++) {
      const s = await command('status');
      if (Object.entries(fields).every(([k, v]) => s[k] === v)) return;
      await sleep(50);
    }
    throw Error('Expected ' + JSON.stringify(fields) + ' got ' + JSON.stringify(await command('status')));
  }
  return {
    command,
    until,
    async stop() {
      await input.close();
      while (!(await output.read()).done) { /* drain notices */ }
      assert((await server.status).success);
    },
  };
}
