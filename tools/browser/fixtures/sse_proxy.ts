// Native, pinned Caddy and a genuine disposable Ze'ev site. No trust-store edits.
import { assert } from '@std/assert';
import { join, until } from '../harness.ts';
import { freePort, root, startFixture } from './erlang.ts';

export const caddyVersion = '2.11.7';

/** Compile only the fixture into caller-owned scratch space; existing libraries must be built. */
export async function startBackend(work: string) {
  const directory = join(work, 'backend');
  const beam = join(directory, 'ebin');
  await Deno.mkdir(beam, { recursive: true });
  const compile = await new Deno.Command('erlc', {
    args: ['-o', beam, join(root, 'scripts/fixtures/sse_proxy_fixture.erl')],
    cwd: root,
    stdout: 'piped',
    stderr: 'piped',
  }).output();
  assert(
    compile.success,
    new TextDecoder().decode(compile.stdout) + new TextDecoder().decode(compile.stderr),
  );
  const backend = await startFixture(
    // Paths travel through environment variables, never through Erlang source interpolation.
    'true = (list_to_integer(erlang:system_info(otp_release)) >= 28), ' +
      'true = code:add_patha(os:getenv("SSE_PROXY_BEAM")), ' +
      'sse_proxy_fixture:start(0, os:getenv("SSE_PROXY_WORK")).',
    'SSE_PROXY_READY ',
    { SSE_PROXY_BEAM: beam, SSE_PROXY_WORK: directory },
  );
  const match = backend.log().match(/SSE_PROXY_READY (\d+)/);
  try {
    assert(match, 'fixture did not report its bound loopback port');
    const port = Number(match[1]);
    return { base: `http://127.0.0.1:${port}`, port, ...backend };
  } catch (error) {
    await backend.stop();
    throw error;
  }
}

/** Run exactly the supplied 2.11.7 binary; never download, install, or stop another Caddy process. */
export async function startProxy(upstreamPort: number, work: string, caddyPath: string, port = freePort()) {
  assert(Number.isInteger(upstreamPort) && upstreamPort > 0 && upstreamPort <= 65535);
  assert(Number.isInteger(port) && port > 0 && port <= 65535);
  const version = await new Deno.Command(caddyPath, { args: ['version'], stdout: 'piped', stderr: 'piped' })
    .output();
  const actual = new TextDecoder().decode(version.stdout).trim();
  assert(
    version.success && /^v2\.11\.7(?:\s|$)/.test(actual),
    `expected Caddy ${caddyVersion}, got ${actual}`,
  );
  const directory = await Deno.makeTempDir({ dir: work, prefix: 'caddy-' });
  const certificate = join(directory, 'cert.pem');
  const key = join(directory, 'key.pem');
  const openssl = join(directory, 'certificate.cnf');
  await Deno.writeTextFile(
    openssl,
    '[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n' +
      '[dn]\nCN=127.0.0.1\n[ext]\nsubjectAltName=IP:127.0.0.1\n' +
      'basicConstraints=critical,CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n' +
      'extendedKeyUsage=serverAuth\n',
  );
  const cert = await new Deno.Command('openssl', {
    args: [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-config',
      openssl,
      '-keyout',
      key,
      '-out',
      certificate,
    ],
    stdout: 'piped',
    stderr: 'piped',
  }).output();
  assert(cert.success, new TextDecoder().decode(cert.stderr));
  await Deno.chmod(key, 0o600);
  const config = join(directory, 'Caddyfile');
  await Deno.writeTextFile(
    config,
    `{
  admin off
  auto_https off
  persist_config off
  grace_period 2s
  servers {
    protocols h1 h2
  }
}
https://127.0.0.1:${port} {
  bind 127.0.0.1
  tls ${JSON.stringify(certificate)} ${JSON.stringify(key)}
  @ordinary not path /events/*
  encode @ordinary gzip
  reverse_proxy 127.0.0.1:${upstreamPort} {
    transport http {
      versions 1.1
    }
  }
}
`,
  );
  const child = new Deno.Command(caddyPath, {
    args: ['run', '--config', config, '--adapter', 'caddyfile'],
    cwd: directory,
    env: { XDG_DATA_HOME: directory, XDG_CONFIG_HOME: directory },
    stdin: 'null',
    stdout: 'piped',
    stderr: 'piped',
  }).spawn();
  let exited = false;
  let log = '';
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
  let stopped:
    | Promise<{ success: boolean; code: number; signal: Deno.Signal | null; forced: boolean }>
    | undefined;
  const stop = () =>
    stopped ??= (async () => {
      let forced = false;
      if (!exited) {
        child.kill('SIGTERM');
        let timer: ReturnType<typeof setTimeout> | undefined;
        try {
          await Promise.race([status, new Promise<void>((resolve) => timer = setTimeout(resolve, 3000))]);
        } finally {
          clearTimeout(timer);
        }
        if (!exited) {
          forced = true;
          child.kill('SIGKILL');
        }
      }
      const result = await status;
      await output;
      // Caller persists log(); certificate/config remain in caller-owned scratch space.
      return { ...result, forced };
    })();
  try {
    await until(
      async () => {
        assert(!exited, `Caddy exited during startup: ${log}`);
        try {
          const socket = await Deno.connect({ hostname: '127.0.0.1', port });
          socket.close();
          return true;
        } catch {
          return false;
        }
      },
      'Caddy did not listen',
      10000,
    );
    return {
      base: `https://127.0.0.1:${port}`,
      port,
      stop,
      log: () => log,
      certificate,
      config,
      version: actual,
    };
  } catch (error) {
    await stop();
    throw new Error(`Caddy startup failed: ${log}`, { cause: error });
  }
}
