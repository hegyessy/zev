import { startServer } from './client.ts';

Deno.test('independent Node client reads, moves, leaves and crosses zones', async () => {
  const server = await startServer();
  try {
    const { port, reader, writer } = server;
    const client = new Deno.Command('node', {
      cwd: new URL('.', import.meta.url),
      args: ['independent.mjs'],
      stdin: 'piped',
      stdout: 'piped',
      stderr: 'piped',
      signal: AbortSignal.timeout(20000),
    }).spawn();
    const input = client.stdin.getWriter();
    try {
      await input.write(new TextEncoder().encode(JSON.stringify({ port, reader, writer })));
    } finally {
      await input.close();
    }
    const result = await client.output();
    if (!result.success || !new TextDecoder().decode(result.stdout).startsWith('PASS ')) {
      throw Error('Independent client failed. Run independent.mjs interactively to diagnose.');
    }
    for (let i = 0; i < 100; i++) {
      const status = await server.command('status');
      if (status.connections === 0 && status.players === 0 && status.subscribers === 0) return;
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    throw Error('Client membership survived disconnect');
  } finally {
    await server.stop();
  }
});
