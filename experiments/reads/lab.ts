import { assert, assertEquals } from '@std/assert';

export const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
export const origin = 'http://127.0.0.1:' + (Deno.env.get('PORT') || '4496');

export async function start() {
  const process = new Deno.Command('escript', {
    cwd: new URL('../../', import.meta.url),
    args: ['experiments/reads/run', 'lab'],
    env: { PORT: new URL(origin).port },
    stdin: 'piped',
    stdout: 'piped',
  }).spawn();
  const writer = process.stdin.getWriter();
  const reader = process.stdout.pipeThrough(new TextDecoderStream())
    .getReader();
  let buffer = '';
  async function command(operation?: string): Promise<Record<string, number>> {
    if (operation) {
      await writer.write(new TextEncoder().encode(operation + '\n'));
    }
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
    return { origin, command, stop };
  } catch (error) {
    await stop();
    throw error;
  }
}
