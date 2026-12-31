// Disposable TLS termination, matching the documented loopback deployment.
// Only these browser contexts ignore the disposable certificate's trust.
import { assert } from '@std/assert';
import { once } from 'node:events';
import * as http from 'node:http';
import * as https from 'node:https';
import type { Duplex } from 'node:stream';

export async function privateLiveEdge(base: string, backend: string) {
  const work = await Deno.makeTempDir({ prefix: 'zev-private-live-tls-' });
  const sockets = new Set<Duplex>();
  const upstreams = new Set<http.ClientRequest>();
  const responses = new Map<http.ServerResponse, string>();
  const config = `${work}/certificate.cnf`;
  await Deno.writeTextFile(
    config,
    '[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n' +
      '[dn]\nCN=127.0.0.1\n[ext]\nsubjectAltName=IP:127.0.0.1\n' +
      'basicConstraints=critical,CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n',
  );
  const result = await new Deno.Command('openssl', {
    args: [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-config',
      config,
      '-keyout',
      `${work}/key.pem`,
      '-out',
      `${work}/cert.pem`,
    ],
    stdout: 'piped',
    stderr: 'piped',
  }).output();
  assert(result.success, new TextDecoder().decode(result.stderr));
  const server = https.createServer({
    key: await Deno.readTextFile(`${work}/key.pem`),
    cert: await Deno.readTextFile(`${work}/cert.pem`),
  }, (request, response) => {
    responses.set(response, request.url || '/');
    const upstream = http.request(new URL(request.url || '/', backend), {
      method: request.method,
      headers: request.headers,
    }, (incoming) => {
      response.writeHead(incoming.statusCode || 502, incoming.headers);
      incoming.pipe(response);
    });
    upstreams.add(upstream);
    upstream.on('close', () => upstreams.delete(upstream));
    upstream.on('error', () => response.destroy());
    response.on('close', () => {
      responses.delete(response);
      upstream.destroy();
    });
    request.pipe(upstream);
  });
  server.on('connection', (socket) => {
    sockets.add(socket);
    socket.on('close', () => sockets.delete(socket));
  });
  server.listen(Number(new URL(base).port), '127.0.0.1');
  await once(server, 'listening');
  return {
    disconnect(path: string) {
      let closed = 0;
      for (const [response, url] of responses) {
        if (url === path) {
          response.destroy();
          closed++;
        }
      }
      return closed;
    },
    async close() {
      for (const request of upstreams) request.destroy();
      for (const socket of sockets) socket.destroy();
      await new Promise<void>((resolve) => server.close(() => resolve()));
      await Deno.remove(work, { recursive: true });
    },
  };
}
