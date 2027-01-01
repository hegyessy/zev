// Disposable loopback TLS terminator. Drop downstream bytes on demand so
// the browser really does lose a reply without a fault switch in the app.
import { assert } from '@std/assert';
import { freePort } from '../../../tools/browser/fixtures/erlang.ts';
import { sleep } from '../../../tools/browser/harness.ts';

const host = '127.0.0.1';

export async function fixture({ socketsLimit = 2, databasePort, writes = 120 }: {
  socketsLimit?: number;
  databasePort?: number;
  writes?: number;
} = {}) {
  const dir = await Deno.makeTempDir();
  const port = freePort();
  const sockets = new Set<Deno.Conn>();
  let edge: Deno.TlsListener | undefined;
  let server: Deno.ChildProcess | undefined;
  let drop = false;
  const pg = !!Deno.env.get('BOARD_TEST_PG_PORT');
  const schema = 'board_' + crypto.randomUUID().replaceAll('-', '');
  let created = false;
  async function database(action: string) {
    const out = await new Deno.Command('escript', {
      args: ['examples/board/test/pg', action, dir, schema],
      env: databasePort ? { BOARD_TEST_PG_PORT: String(databasePort) } : {},
    }).output();
    assert(out.success, 'Database fixture ' + action + ' failed');
  }
  function disconnect(conn: Deno.Conn) {
    sockets.delete(conn);
    try {
      conn.close();
    } catch (e) {
      if (!(e instanceof Deno.errors.BadResource)) throw e;
    }
  }
  async function stop() {
    if (server) {
      try {
        server.kill('SIGKILL');
      } catch (e) {
        if (!(e instanceof Deno.errors.NotFound)) throw e;
      }
      await server.status;
      server = undefined;
    }
    for (const s of sockets) disconnect(s);
  }
  async function close() {
    edge?.close();
    await stop();
    try {
      if (created) await database('drop');
    } finally {
      await Deno.remove(dir, { recursive: true });
    }
  }
  try {
    const key = dir + '/key.pem';
    const cert = dir + '/cert.pem';
    const tls = await new Deno.Command('openssl', {
      args: [
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-keyout',
        key,
        '-out',
        cert,
        '-subj',
        '/CN=127.0.0.1',
        '-addext',
        'subjectAltName=IP:127.0.0.1',
      ],
    }).output();
    assert(tls.success, new TextDecoder().decode(tls.stderr));
    edge = Deno.listenTls({
      hostname: host,
      port: 0,
      key: await Deno.readTextFile(key),
      cert: await Deno.readTextFile(cert),
    });
    const origin = 'https://' + host + ':' + edge.addr.port;
    if (pg) {
      await database('create');
      created = true;
    }
    const env = {
      BOARD_DIR: dir,
      BOARD_DATABASE: pg ? 'postgres' : 'sqlite',
      BOARD_PORT: String(port),
      BOARD_ORIGIN: origin,
      BOARD_SOCKETS: String(socketsLimit),
      BOARD_WRITES: String(writes),
    };
    const token = crypto.randomUUID().replaceAll('-', '') + crypto.randomUUID().replaceAll('-', '');
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token));
    const grant = dir + '/credentials/' + new Uint8Array(digest).toHex();
    await Deno.mkdir(dir + '/credentials');
    await Deno.writeTextFile(grant, 'editor');
    const cmd = (action: string) =>
      new Deno.Command('examples/board/run', {
        args: [action],
        env,
        stdout: 'inherit',
        stderr: 'inherit',
      });
    const installed = await cmd('install').spawn().status;
    assert(installed.success);
    const start = async () => {
      server = cmd('serve').spawn();
      for (let n = 0; n < 100; n++) {
        try {
          const res = await fetch('http://' + host + ':' + port + '/ready', {
            signal: AbortSignal.timeout(1000),
            headers: { connection: 'close' },
          });
          await res.body?.cancel();
          if (res.ok) return;
        } catch { /* listener starting */ }
        await sleep(100);
      }
      throw Error('board did not become ready');
    };

    const proxy = async (client: Deno.TlsConn) => {
      sockets.add(client);
      let backend: Deno.TcpConn | undefined;
      try {
        backend = await Deno.connect({ hostname: host, port });
        sockets.add(backend);
        const filter = new TransformStream<Uint8Array, Uint8Array>({
          transform(chunk, out) {
            if (!drop) out.enqueue(chunk);
          },
        });
        await Promise.race([
          client.readable.pipeTo(backend.writable),
          backend.readable.pipeThrough(filter).pipeTo(client.writable),
        ]);
      } catch {
        /* browser closed or service killed */
      } finally {
        for (const conn of [client, backend]) {
          if (conn) {
            disconnect(conn);
          }
        }
      }
    };
    const accept = async (listener: Deno.TlsListener) => {
      for await (const conn of listener) void proxy(conn);
    };
    void accept(edge);
    await start();
    return {
      origin,
      token,
      fault: (action: 'reject' | 'allow' | 'hide' | 'restore') => database(action),
      native: 'ws://' + host + ':' + port + '/native',
      interrupt: () => {
        drop = true;
      },
      restart: async () => {
        await stop();
        drop = false;
        await start();
      },
      revoke: () => Deno.remove(grant),
      suspendGrants: () => Deno.rename(dir + '/credentials', dir + '/offline'),
      restoreGrants: () => Deno.rename(dir + '/offline', dir + '/credentials'),
      close,
    };
  } catch (err) {
    await close();
    throw err;
  }
}
