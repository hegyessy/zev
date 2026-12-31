// Shared lifecycle for the manual suites' compiled Erlang fixture.
import { assert } from '@std/assert';
import { exists, join, until } from '../harness.ts';

export const root = Deno.realPathSync(new URL('../../../', import.meta.url));

export function freePort(): number {
  const listener = Deno.listen({ hostname: '127.0.0.1', port: 0 });
  const port = listener.addr.port;
  listener.close();
  return port;
}

export function freePorts(count: number): number[] {
  const ports = new Set<number>();
  while (ports.size < count) ports.add(freePort());
  return [...ports];
}

export async function startFixture(code: string, ready: string, env: Record<string, string> = {}) {
  const libraries = join(root, '_build/test/lib');
  assert(exists(libraries), 'run rebar3 eunit from the framework root first');
  const paths: string[] = [];
  for await (const app of Deno.readDir(libraries)) {
    for (const directory of ['ebin', 'test']) {
      const path = join(root, '_build/test/lib', app.name, directory);
      if (exists(path)) paths.push(path);
    }
  }
  const child = new Deno.Command('erl', {
    args: ['-noshell', '-pa', ...paths, '-eval', code],
    cwd: root,
    env,
    stdin: 'null',
    stdout: 'piped',
    stderr: 'piped',
  }).spawn();
  let log = '', exited = false;
  const status = child.status.then((value) => {
    exited = true;
    return value;
  });
  const capture = async (stream: ReadableStream<Uint8Array>) => {
    const decoder = new TextDecoder();
    for await (const chunk of stream) log += decoder.decode(chunk, { stream: true });
    log += decoder.decode();
  };
  const output = Promise.all([capture(child.stdout), capture(child.stderr)]);
  const stop = async () => {
    if (!exited) {
      child.kill('SIGTERM');
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        await Promise.race([
          status,
          new Promise<void>((resolve) => {
            timer = setTimeout(resolve, 3000);
          }),
        ]);
      } finally {
        clearTimeout(timer);
      }
      if (!exited) child.kill('SIGKILL');
    }
    await status;
    await output;
  };
  try {
    await until(
      () => {
        assert(!exited, `Erlang fixture exited before ${ready}: ${log}`);
        return log.includes(ready);
      },
      `Erlang fixture did not announce ${ready}`,
      15000,
    );
  } catch (error) {
    await stop();
    throw new Error(`Erlang fixture failed: ${log}`, { cause: error });
  }
  return { log: () => log, stop };
}
