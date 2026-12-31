// Run from tools/browser. Only a fresh temporary directory is used for SQLite.
import { assert, assertEquals } from '@std/assert';

export const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
export const origin = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4484');
export const key = crypto.randomUUID();

export async function start(dir: string, mode = 'lab') {
  const process = new Deno.Command('escript', {
    cwd: new URL('../../', import.meta.url),
    args: ['experiments/commons/run', mode],
    env: { PORT: new URL(origin).port, BOARD_KEY: key, COMMONS_TEST_DIR: dir },
    stdin: 'piped',
    stdout: 'piped',
  }).spawn();
  const writer = process.stdin.getWriter();
  const reader = process.stdout.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = '';
  async function command(operation?: string): Promise<Record<string, number>> {
    if (operation) await writer.write(new TextEncoder().encode(operation + '\n'));
    while (true) {
      const index = buffer.indexOf('\n');
      if (index < 0) {
        const r = await reader.read();
        if (r.done) throw Error('server stopped');
        buffer += r.value;
        continue;
      }
      const line = buffer.slice(0, index);
      buffer = buffer.slice(index + 1);
      if (line.startsWith('RESULT ')) return JSON.parse(line.slice(7));
      console.error(line);
    }
  }
  async function stop() {
    await writer.close();
    while (true) {
      const next = await reader.read();
      if (next.done) break;
      console.error(next.value);
    }
    assert((await process.status).success);
  }
  try {
    assertEquals((await command()).ready, Number(new URL(origin).port));
    return { command, stop };
  } catch (error) {
    await stop();
    throw error;
  }
}

export async function isolated(run: (dir: string) => Promise<void>) {
  const dir = await Deno.makeTempDir({ prefix: 'zev-commons-' });
  try {
    await run(dir);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}
