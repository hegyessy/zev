// Opt-in local service fixture. Versions follow Supabase's official compose:
// https://github.com/supabase/supabase/blob/master/docker/docker-compose.yml
// Requires Apple container, openssl and permission to listen/run subprocesses.
// Every database, SMTP message, credential and certificate belongs to this run.
import { assert } from '@std/assert';
import { join, sleep, until } from '../harness.ts';
import { freePort, root } from './erlang.ts';

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const images = {
  db: 'docker.io/library/postgres:17.9-bookworm',
  auth: 'docker.io/supabase/gotrue:v2.196.0',
  rest: 'docker.io/postgrest/postgrest:v14.17',
};

function base64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
}
function random(): string {
  return base64url(crypto.getRandomValues(new Uint8Array(32)));
}

async function command(executable: string, args: string[], input?: string): Promise<string> {
  const child = new Deno.Command(executable, {
    args,
    cwd: root,
    stdin: input === undefined ? 'null' : 'piped',
    stdout: 'piped',
    stderr: 'piped',
  }).spawn();
  const timer = setTimeout(() => {
    try {
      child.kill('SIGKILL');
    } catch { /* already exited */ }
  }, 180000);
  try {
    if (input !== undefined) {
      const writer = child.stdin.getWriter();
      await writer.write(encoder.encode(input));
      await writer.close();
    }
    const result = await child.output();
    // Do not expose service environment, email links or synthetic passwords in
    // errors. Container logs can be inspected explicitly while debugging.
    assert(result.success, `${executable} ${args[0]} failed (exit ${result.code})`);
    return decoder.decode(result.stdout);
  } finally {
    clearTimeout(timer);
  }
}

async function certificate(work: string) {
  const caFile = join(work, 'ca.pem');
  const certFile = join(work, 'server.pem');
  const keyFile = join(work, 'server.key');
  await command('openssl', [
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-days',
    '1',
    '-subj',
    '/CN=Zeve disposable fixture CA',
    '-addext',
    'basicConstraints=critical,CA:TRUE',
    '-keyout',
    join(work, 'ca.key'),
    '-out',
    caFile,
  ]);
  await command('openssl', [
    'req',
    '-new',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-subj',
    '/CN=localhost',
    '-keyout',
    keyFile,
    '-out',
    join(work, 'server.csr'),
  ]);
  await Deno.writeTextFile(
    join(work, 'extensions.cnf'),
    'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\n' +
      'keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n',
  );
  await command('openssl', [
    'x509',
    '-req',
    '-in',
    join(work, 'server.csr'),
    '-CA',
    caFile,
    '-CAkey',
    join(work, 'ca.key'),
    '-CAcreateserial',
    '-days',
    '1',
    '-extfile',
    join(work, 'extensions.cnf'),
    '-out',
    certFile,
  ]);
  await Deno.chmod(keyFile, 0o600);
  await Deno.chmod(join(work, 'ca.key'), 0o600);
  return { caFile, cert: await Deno.readTextFile(certFile), key: await Deno.readTextFile(keyFile) };
}

type Email = { address: string; body: string };

function captureSMTP(hostname: string) {
  const listener = Deno.listen({ hostname, port: 0 });
  const connections = new Set<Deno.Conn>();
  const emails: Email[] = [];
  let stopped = false;
  const serve = async (conn: Deno.Conn) => {
    connections.add(conn);
    let buffer = '', data = false, body = '', address = '';
    const reply = (text: string) => conn.write(encoder.encode(text + '\r\n'));
    try {
      await reply('220 localhost fixture SMTP');
      for await (const chunk of conn.readable) {
        buffer += decoder.decode(chunk);
        assert(buffer.length + body.length < 1048576, 'fixture SMTP message too large');
        let newline;
        while ((newline = buffer.indexOf('\r\n')) >= 0) {
          const line = buffer.slice(0, newline);
          buffer = buffer.slice(newline + 2);
          if (data) {
            if (line === '.') {
              emails.push({ address: address.toLowerCase(), body });
              data = false;
              body = '';
              await reply('250 captured locally');
            } else body += line.replace(/^\.\./, '.') + '\r\n';
          } else if (/^(EHLO|HELO) /i.test(line)) await reply('250 localhost');
          else if (/^MAIL FROM:/i.test(line)) await reply('250 sender accepted');
          else if (/^RCPT TO:/i.test(line)) {
            address = line.replace(/^RCPT TO:\s*/i, '').replace(/^<|>.*$/g, '').trim();
            await reply('250 recipient captured locally');
          } else if (/^DATA$/i.test(line)) {
            data = true;
            await reply('354 end with dot');
          } else if (/^QUIT$/i.test(line)) {
            await reply('221 goodbye');
            return;
          } else if (/^(RSET|NOOP)$/i.test(line)) await reply('250 ok');
          else await reply('502 unsupported');
        }
      }
    } catch {
      /* disconnect/stop abandons an incomplete message */
    } finally {
      connections.delete(conn);
      try {
        conn.close();
      } catch { /* readable may already close it */ }
    }
  };
  const serving = (async () => {
    try {
      for await (const conn of listener) void serve(conn);
    } catch (error) {
      if (!stopped) throw error;
    }
  })();
  return {
    port: listener.addr.port,
    async emailLink(address: string) {
      await until(
        () => emails.some((email) => email.address === address.toLowerCase()),
        'GoTrue did not send a confirmation/recovery email to local SMTP',
        20000,
      );
      const index = emails.findIndex((email) => email.address === address.toLowerCase());
      const email = emails.splice(index, 1)[0];
      // GoTrue's default HTML mail is quoted-printable; preserve its real verify
      // link rather than substituting a fixture callback or custom template.
      const html = email.body.replace(/=\r\n/g, '').replace(
        /=([0-9A-F]{2})/gi,
        (_, hex) => String.fromCharCode(parseInt(hex, 16)),
      ).replaceAll('&amp;', '&');
      const link = html.match(/https?:\/\/[^\s"<>]+\/verify\?[^\s"<>]+/);
      assert(link, 'provider email did not contain a verification link');
      return link[0];
    },
    async stop() {
      if (stopped) return;
      stopped = true;
      listener.close();
      for (const conn of connections) {
        try {
          conn.close();
        } catch { /* already closed */ }
      }
      await serving;
      emails.length = 0;
    },
  };
}

export async function startSupabaseFixture(origin: string) {
  const site = new URL(origin);
  assert(
    ['http:', 'https:'].includes(site.protocol) && site.origin === origin,
    'expected application origin',
  );
  const work = await Deno.makeTempDir({ prefix: 'zev-supabase-services-' });
  await Deno.chmod(work, 0o700);
  const prefix = `zev-auth-${crypto.randomUUID().slice(0, 8)}`;
  const owned: string[] = [];
  let smtp: ReturnType<typeof captureSMTP> | undefined;
  let proxy: Deno.HttpServer | undefined;
  let stopped = false, refreshes = 0;
  const stop = async () => {
    if (stopped) return;
    stopped = true;
    const failures: unknown[] = [];
    if (proxy) {
      try {
        await proxy.shutdown();
      } catch (error) {
        failures.push(error);
      }
      proxy = undefined;
    }
    if (smtp) {
      try {
        await smtp.stop();
      } catch (error) {
        failures.push(error);
      }
      smtp = undefined;
    }
    for (const name of owned.toReversed()) {
      try {
        await command('container', ['stop', name]);
      } catch { /* failed starts may already be stopped */ }
      try {
        await command('container', ['delete', name]);
      } catch (error) {
        // Image download failure can precede container creation. A remaining
        // owned container is a cleanup error; an absent one needs no deletion.
        try {
          await command('container', ['inspect', name]);
          failures.push(error);
        } catch { /* never created/already removed */ }
      }
    }
    await Deno.remove(work, { recursive: true });
    assert(failures.length === 0, 'disposable Supabase fixture cleanup failed');
  };
  const run = async (kind: keyof typeof images, environment: Record<string, string>) => {
    const name = `${prefix}-${kind}`;
    const envFile = join(work, `${kind}.env`);
    await Deno.writeTextFile(
      envFile,
      Object.entries(environment).map(([key, value]) => `${key}=${value}`).join('\n') + '\n',
      { mode: 0o600 },
    );
    // Register before start: even a failed image/process start must be cleaned.
    owned.push(name);
    const port = kind === 'db' ? undefined : freePort();
    await command('container', [
      'run',
      '-d',
      '--name',
      name,
      '--memory',
      '512M',
      '--cpus',
      '2',
      '--env-file',
      envFile,
      ...(port === undefined ? [] : ['-p', `127.0.0.1:${port}:${kind === 'auth' ? 9999 : 3000}`]),
      images[kind],
    ]);
    const inspection = JSON.parse(await command('container', ['inspect', name]));
    const network = inspection[0].status.networks[0];
    return {
      name,
      ip: network.ipv4Address.split('/')[0] as string,
      gateway: network.ipv4Gateway as string,
      port,
    };
  };
  try {
    const password = random(), jwtSecret = random();
    const publishableKey = `sb_publishable_${random()}`, secretKey = `sb_secret_${random()}`;
    const tls = await certificate(work);
    const db = await run('db', { POSTGRES_PASSWORD: password, POSTGRES_DB: 'zev_fixture' });
    await until(
      async () => {
        try {
          await command('container', [
            'exec',
            db.name,
            'pg_isready',
            '-h',
            '127.0.0.1',
            '-U',
            'postgres',
            '-d',
            'zev_fixture',
          ]);
          return true;
        } catch {
          return false;
        }
      },
      'fixture PostgreSQL did not become ready',
      30000,
    );
    const bootstrap = `
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create role authenticator login password '${password}' noinherit;
grant anon, authenticated, service_role to authenticator;
create schema auth;
alter role postgres in database zev_fixture set search_path = auth, public;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claims', true)::json->>'sub', '')::uuid
$$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
`;
    const schema = await Deno.readTextFile(join(root, 'apps/zev_cli/priv/supabase/supabase_schema.txt'));
    await command('container', [
      'exec',
      '-i',
      db.name,
      'psql',
      '-v',
      'ON_ERROR_STOP=1',
      '-U',
      'postgres',
      '-d',
      'zev_fixture',
    ], bootstrap + schema);
    smtp = captureSMTP(db.gateway);
    let authPort = 0, restPort = 0;
    const signingKey = await crypto.subtle.importKey(
      'raw',
      encoder.encode(jwtSecret),
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['sign'],
    );
    const header = base64url(encoder.encode(JSON.stringify({ alg: 'HS256', typ: 'JWT' })));
    const payload = base64url(
      encoder.encode(JSON.stringify({ role: 'service_role', exp: Math.floor(Date.now() / 1000) + 7200 })),
    );
    const input = `${header}.${payload}`;
    const serviceJWT = `${input}.${
      base64url(new Uint8Array(await crypto.subtle.sign('HMAC', signingKey, encoder.encode(input))))
    }`;
    proxy = Deno.serve(
      { hostname: '127.0.0.1', port: 0, cert: tls.cert, key: tls.key, onListen() {} },
      async (request) => {
        const target = new URL(request.url);
        const auth = target.pathname.startsWith('/auth/v1/'),
          rest = target.pathname.startsWith('/rest/v1/');
        if (!auth && !rest) return new Response('not found', { status: 404 });
        const key = request.headers.get('apikey');
        // Verification links are public and carry GoTrue's own one-use token.
        const verify = auth && target.pathname === '/auth/v1/verify' && request.method === 'GET';
        if (!verify && key !== publishableKey && key !== secretKey) {
          return new Response('invalid API key', { status: 401 });
        }
        const headers = new Headers(request.headers);
        headers.delete('host');
        headers.delete('apikey');
        headers.delete('content-length');
        if (rest && key === secretKey) headers.set('authorization', `Bearer ${serviceJWT}`);
        const prefix = auth ? '/auth/v1' : '/rest/v1';
        const upstream = `http://127.0.0.1:${auth ? authPort : restPort}${
          target.pathname.slice(prefix.length)
        }${target.search}`;
        if (
          auth && target.pathname === '/auth/v1/token' &&
          target.searchParams.get('grant_type') === 'refresh_token'
        ) refreshes++;
        try {
          return await fetch(upstream, {
            method: request.method,
            headers,
            body: ['GET', 'HEAD'].includes(request.method) ? undefined : await request.arrayBuffer(),
            redirect: 'manual',
            signal: AbortSignal.timeout(15000),
          });
        } catch {
          return new Response('upstream unavailable', { status: 502 });
        }
      },
    );
    const url = `https://127.0.0.1:${(proxy.addr as Deno.NetAddr).port}`;
    const auth = await run('auth', {
      GOTRUE_API_HOST: '0.0.0.0',
      GOTRUE_API_PORT: '9999',
      API_EXTERNAL_URL: `${url}/auth/v1`,
      GOTRUE_DB_DRIVER: 'postgres',
      GOTRUE_DB_DATABASE_URL: `postgres://postgres:${password}@${db.ip}:5432/zev_fixture`,
      GOTRUE_SITE_URL: origin,
      GOTRUE_URI_ALLOW_LIST: `${origin}/auth/callback`,
      GOTRUE_DISABLE_SIGNUP: 'false',
      GOTRUE_JWT_ADMIN_ROLES: 'service_role',
      GOTRUE_JWT_AUD: 'authenticated',
      GOTRUE_JWT_DEFAULT_GROUP_NAME: 'authenticated',
      GOTRUE_JWT_EXP: '60',
      GOTRUE_JWT_SECRET: jwtSecret,
      GOTRUE_JWT_ISSUER: `${url}/auth/v1`,
      GOTRUE_EXTERNAL_EMAIL_ENABLED: 'true',
      GOTRUE_MAILER_AUTOCONFIRM: 'false',
      GOTRUE_EXTERNAL_PHONE_ENABLED: 'false',
      GOTRUE_SMTP_ADMIN_EMAIL: 'fixture@example.test',
      GOTRUE_SMTP_HOST: db.gateway,
      GOTRUE_SMTP_PORT: `${smtp.port}`,
      GOTRUE_SMTP_SENDER_NAME: 'Local fixture',
      GOTRUE_SMTP_MAX_FREQUENCY: '1ms',
      GOTRUE_RATE_LIMIT_EMAIL_SENT: '1000',
      GOTRUE_MAILER_URLPATHS_INVITE: '/auth/v1/verify',
      GOTRUE_MAILER_URLPATHS_CONFIRMATION: '/auth/v1/verify',
      GOTRUE_MAILER_URLPATHS_RECOVERY: '/auth/v1/verify',
      GOTRUE_MAILER_URLPATHS_EMAIL_CHANGE: '/auth/v1/verify',
    });
    authPort = auth.port!;
    const rest = await run('rest', {
      PGRST_DB_URI: `postgres://authenticator:${password}@${db.ip}:5432/zev_fixture`,
      PGRST_DB_SCHEMAS: 'public',
      PGRST_DB_ANON_ROLE: 'anon',
      PGRST_JWT_SECRET: jwtSecret,
      PGRST_DB_USE_LEGACY_GUCS: 'false',
      PGRST_SERVER_HOST: '0.0.0.0',
    });
    restPort = rest.port!;
    let health = 'not checked';
    try {
      await until(
        async () => {
          try {
            const responses = await Promise.all([
              fetch(`http://127.0.0.1:${authPort}/health`, { signal: AbortSignal.timeout(1000) }),
              fetch(`http://127.0.0.1:${restPort}/`, { signal: AbortSignal.timeout(1000) }),
            ]);
            await Promise.all(responses.map((response) => response.body?.cancel()));
            health = responses.map((response) => response.status).join('/');
            return responses.every((response) => response.ok);
          } catch (error) {
            health = error instanceof Error ? error.name : 'connection failed';
            await sleep(100);
            return false;
          }
        },
        'GoTrue/PostgREST did not become ready',
        30000,
      );
    } catch {
      throw new Error(`GoTrue/PostgREST health check failed (${health})`);
    }
    return {
      url,
      caFile: tls.caFile,
      publishableKey,
      secretKey,
      emailLink: smtp.emailLink,
      refreshCount: () => refreshes,
      stop,
    };
  } catch (error) {
    try {
      await stop();
    } catch { /* preserve original startup failure */ }
    throw error;
  }
}
