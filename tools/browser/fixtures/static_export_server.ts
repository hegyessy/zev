// Deliberately serves files only: no Ze'ev modules, routes, or application process.
const [directory, port] = Deno.args;
const types: Record<string, string> = {
  html: 'text/html; charset=utf-8',
  css: 'text/css; charset=utf-8',
  js: 'text/javascript; charset=utf-8',
  json: 'application/json',
  png: 'image/png',
  txt: 'text/plain; charset=utf-8',
};

Deno.serve({ hostname: '127.0.0.1', port: Number(port) }, async (request) => {
  const url = new URL(request.url);
  const path = decodeURIComponent(url.pathname);
  if (path.split('/').some((part) => part === '.' || part === '..')) {
    return new Response('Invalid path', { status: 400 });
  }
  let file = directory + path;
  try {
    if ((await Deno.stat(file)).isDirectory) {
      if (!path.endsWith('/')) {
        url.pathname += '/';
        return Response.redirect(url, 301);
      }
      file += 'index.html';
    }
    const handle = await Deno.open(file);
    const headers = { 'content-type': types[file.split('.').pop() || ''] || 'application/octet-stream' };
    if (request.method === 'HEAD') {
      handle.close();
      return new Response(null, { headers });
    }
    return new Response(handle.readable, { headers });
  } catch (error) {
    if (error instanceof Deno.errors.NotFound) return new Response('Not found', { status: 404 });
    throw error;
  }
});
