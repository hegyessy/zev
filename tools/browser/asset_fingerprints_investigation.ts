// Evidence only: a build/hosting prototype, not a Ze'ev integration or publisher.
import { assert, assertEquals, assertNotEquals, assertRejects } from '@std/assert';
import * as esbuild from 'esbuild';
import { engines, join, launch, pageErrors } from './harness.ts';

type Manifest = {
  version: number;
  build: string;
  entries: Record<string, string>;
  files: Record<string, { sha256: string; bytes: number }>;
};
type Snapshot = { manifest: Manifest; bodies: Record<string, Uint8Array<ArrayBuffer>> };

async function hash(bytes: string | Uint8Array<ArrayBuffer>): Promise<string> {
  const input = typeof bytes === 'string' ? new TextEncoder().encode(bytes) : bytes;
  return new Uint8Array(await crypto.subtle.digest('SHA-256', input))
    .reduce((hex, byte) => hex + byte.toString(16).padStart(2, '0'), '');
}
const sorted = <T>(object: Record<string, T>): [string, T][] =>
  Object.keys(object).sort().map((key) => [key, object[key]]);
const buildID = (manifest: Manifest) =>
  hash(JSON.stringify([
    1,
    sorted(manifest.entries),
    sorted(manifest.files).map(([name, value]) => [name, value.sha256, value.bytes]),
  ]));
const safePath = (name: string) =>
  /^[a-zA-Z0-9_.-]+(?:\/[a-zA-Z0-9_.-]+)*$/.test(name) &&
  !name.split('/').some((part) => part.startsWith('.'));

async function build(root: string, revision: string, imageRevision = revision): Promise<Snapshot> {
  await Deno.mkdir(root);
  root = await Deno.realPath(root);
  await Deno.writeTextFile(
    join(root, 'app.js'),
    `
    import './app.css'; import icon from './icon.svg';
    document.querySelector('img').src = new URL(icon, import.meta.url).href;
    window.loadCard = async () => (await import('./card.js')).show();
    document.body.dataset.ready = '${revision}';`,
  );
  await Deno.writeTextFile(
    join(root, 'card.js'),
    `
    import icon from './icon.svg';
    export function show() {
      document.querySelector('aside img').src = new URL(icon, import.meta.url).href;
      document.body.dataset.card = '${revision}';
    }`,
  );
  await Deno.writeTextFile(
    join(root, 'app.css'),
    `@import './card.css'; .card { background-image: url('./icon.svg'); }`,
  );
  await Deno.writeTextFile(join(root, 'card.css'), '.card { width: 100px; height: 100px; }');
  const svg = await Deno.readTextFile(
    new URL('../../docs/site/priv/docs/snippets/assets_svg.txt', import.meta.url),
  );
  await Deno.writeTextFile(join(root, 'icon.svg'), svg.replace('</svg>', `<!-- ${imageRevision} --></svg>`));
  const result = await esbuild.build({
    absWorkingDir: root,
    entryPoints: { app: 'app.js' },
    outdir: 'out',
    bundle: true,
    splitting: true,
    format: 'esm',
    minify: true,
    loader: { '.svg': 'file' },
    entryNames: '[name]-[hash]',
    chunkNames: '[name]-[hash]',
    assetNames: 'media/[name]-[hash]',
    sourcemap: false,
    write: false,
    metafile: true,
  });
  const bodies = Object.fromEntries(result.outputFiles.map((file) => [
    file.path.slice(join(root, 'out').length + 1),
    new Uint8Array(file.contents),
  ]));
  const entry = Object.entries(result.metafile.outputs).find(([name, info]) =>
    name.endsWith('.js') && info.entryPoint === 'app.js'
  );
  assert(entry);
  const [jsName, jsMeta] = entry;
  assert(jsMeta.cssBundle);
  const manifest: Manifest = {
    build: '',
    version: 1,
    entries: { app_js: jsName.slice(4), app_css: jsMeta.cssBundle.slice(4) },
    files: Object.fromEntries(
      await Promise.all(
        sorted(bodies).map(async (
          [name, bytes],
        ) => [name, { sha256: await hash(bytes), bytes: bytes.length }]),
      ),
    ),
  };
  manifest.build = await buildID(manifest);
  await validate({ manifest, bodies });
  return { manifest, bodies };
}

async function validate({ manifest, bodies }: Snapshot) {
  assertEquals(manifest.version, 1);
  assertEquals(Object.keys(bodies).sort(), Object.keys(manifest.files).sort());
  for (const [name, bytes] of sorted(bodies)) {
    assert(safePath(name));
    // This adapter's deliberately bounded layout keeps imported JS file URLs usable.
    assert(!name.endsWith('.js') || !name.includes('/'));
    assertEquals(manifest.files[name].sha256, await hash(bytes));
    assertEquals(manifest.files[name].bytes, bytes.length);
  }
  for (const [logical, target] of sorted(manifest.entries)) {
    assert(/^[a-z][a-z0-9_]*$/.test(logical) && Object.hasOwn(bodies, target));
  }
  assertEquals(manifest.build, await buildID(manifest));
}

function serve(handler: (request: Request) => Response) {
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, handler);
  return { server, base: `http://127.0.0.1:${server.addr.port}` };
}

try {
  assertEquals(esbuild.version, '0.28.2', 'Recheck the evidence when changing the pinned compiler');
  const temporary = await Deno.makeTempDir({ prefix: 'zev-fingerprints-' });
  let assets: ReturnType<typeof serve> | undefined, pages: ReturnType<typeof serve> | undefined;
  try {
    const first = await build(join(temporary, 'first'), 'first');
    const repeated = await build(join(temporary, 'different-directory'), 'first');
    const second = await build(join(temporary, 'second'), 'second');
    const imageOnly = await build(join(temporary, 'image-only'), 'first', 'second');
    assertNotEquals(imageOnly.manifest.entries.app_css, first.manifest.entries.app_css);
    assertNotEquals(imageOnly.manifest.entries.app_js, first.manifest.entries.app_js);
    assertEquals(repeated.manifest, first.manifest);
    assertNotEquals(second.manifest.build, first.manifest.build);
    assertNotEquals(second.manifest.entries.app_css, first.manifest.entries.app_css);
    assertNotEquals(second.manifest.entries.app_js, first.manifest.entries.app_js);
    const stored = new Map<string, Snapshot>();
    let active: Manifest = first.manifest;
    // Both origins follow the prefix selected for the current browser journey.
    let prefix = '/static';
    const publish = async (snapshot: Snapshot) => {
      await validate(snapshot); // Validate the entire graph before changing the active pointer.
      stored.set(snapshot.manifest.build, snapshot);
      active = snapshot.manifest;
    };
    await publish(first);
    const missing = { ...second, bodies: { ...second.bodies } };
    const chunk = Object.keys(missing.bodies).find((name) => name.startsWith('card-'));
    assert(chunk);
    delete missing.bodies[chunk];
    await assertRejects(() => publish(missing));
    assertEquals(active.build, first.manifest.build);
    const stale = {
      ...second,
      bodies: { ...second.bodies, [second.manifest.entries.app_css]: new TextEncoder().encode('changed') },
    };
    await assertRejects(() => publish(stale));
    const badEntry = { ...second, manifest: { ...second.manifest, entries: { app_js: '../private' } } };
    await assertRejects(() => publish(badEntry));
    const types: Record<string, string> = {
      '.js': 'text/javascript',
      '.css': 'text/css',
      '.svg': 'image/svg+xml',
    };
    assets = serve((request) => {
      const pathname = new URL(request.url).pathname;
      const relative = pathname.slice(prefix.length + 1);
      const slash = relative.indexOf('/');
      const id = relative.slice(0, slash), name = relative.slice(slash + 1);
      const snapshot = stored.get(id);
      const bytes = pathname.startsWith(prefix + '/') && snapshot &&
          Object.hasOwn(snapshot.bodies, name)
        ? snapshot.bodies[name]
        : undefined;
      return new Response(bytes || 'missing', {
        status: bytes ? 200 : 404,
        headers: {
          'content-type': types[name.slice(name.lastIndexOf('.'))] || 'image/svg+xml',
          'access-control-allow-origin': '*',
          'cache-control': bytes ? 'public, max-age=31536000, immutable' : 'no-store',
        },
      });
    });
    pages = serve(() => {
      const base = `${assets!.base}${prefix}/${active.build}/`;
      return new Response(
        `<link rel="stylesheet" href="${base}${active.entries.app_css}">
        <div class="card"><img alt="notebook"></div><aside><img alt="late notebook"></aside>
        <script type="module" src="${base}${active.entries.app_js}"></script>`,
        { headers: { 'content-type': 'text/html', 'cache-control': 'no-store' } },
      );
    });
    for (const engine of engines(['chromium', 'webkit'])) {
      const browser = await launch(engine);
      try {
        for (prefix of ['/static', '/nested/assets']) {
          await publish(first);
          const oldPage = await browser.newPage();
          const oldErrors = pageErrors(oldPage);
          await oldPage.goto(pages.base + '/notes/old-page');
          await oldPage.waitForFunction(() =>
            document.body.dataset.ready === 'first' &&
            (document.querySelector('img') as HTMLImageElement).naturalWidth > 0
          );
          const background = await oldPage.locator('.card').evaluate((el) =>
            getComputedStyle(el).backgroundImage
          );
          assert(background.includes(`${prefix}/${first.manifest.build}/media/`));
          assertEquals((await oldPage.request.get(background.slice(5, -2))).status(), 200);
          await publish(second);
          const newPage = await browser.newPage();
          const newErrors = pageErrors(newPage);
          await newPage.goto(pages.base + '/notes/new-page');
          await newPage.waitForFunction(() =>
            document.body.dataset.ready === 'second' &&
            (document.querySelector('img') as HTMLImageElement).naturalWidth > 0
          );
          await oldPage.evaluate('window.loadCard()');
          await oldPage.waitForFunction(() =>
            document.body.dataset.card === 'first' &&
            (document.querySelector('aside img') as HTMLImageElement).naturalWidth > 0
          );
          await newPage.evaluate('window.loadCard()');
          await newPage.waitForFunction(() =>
            document.body.dataset.card === 'second' &&
            (document.querySelector('aside img') as HTMLImageElement).naturalWidth > 0
          );
          await publish(first); // Roll back only the page/manifest pointer, retaining both graphs.
          await newPage.reload();
          await newPage.waitForFunction(() => document.body.dataset.ready === 'first');
          assertEquals([...oldErrors, ...newErrors], []);
          await oldPage.close();
          await newPage.close();
        }
      } finally {
        await browser.close();
      }
      console.log(
        `PASS: ${engine.name()}, default/nested prefixes, separate asset origin, CSS/imported images, deferred chunks, retained old pages, rollback.`,
      );
    }
    console.log(
      `PASS: deterministic build IDs, reference propagation, incomplete/stale publication rejection. ${
        Object.keys(first.bodies).length
      } files per build.`,
    );
  } finally {
    for (const fixture of [pages, assets]) {
      if (fixture) {
        await fixture.server.shutdown();
      }
    }
    await Deno.remove(temporary, { recursive: true });
  }
} finally {
  esbuild.stop();
}
