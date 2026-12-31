# Ze'ev documentation website

`zev_docs` is the website for developers learning and using Ze'ev. It runs on the
current framework checkout, not separately downloaded release packages.
Read the published guides at [hegyessy.github.io/zev-docs](https://hegyessy.github.io/zev-docs/).

From the repository root, with Erlang/OTP 28+ and rebar3 installed:

```sh
cd docs/site
bin/zev server
```

The first build downloads and verifies the pinned standalone Tailwind compiler.
Source CSS is committed under `assets/`; generated
`priv/static/built/tailwind.css` and the compiler cache are Git-ignored.
The root rebar compile hook rebuilds the stylesheet for normal builds and tests.

Open the printed URL (normally `http://localhost:8080/`). Stop with `q().`.
The local launcher uses the checkout's CLI. Older installed CLI releases assume
shared applications live under `apps/APP`, so use this launcher after the move.
The `.zev` file selects this application while building from the repository root.

## Website contents

| Location | Purpose |
| --- | --- |
| `priv/views/layouts/` | Shared page layout and section links |
| `priv/views/docs/` | Guides and reference pages |
| `priv/static/docs.js` | Optional guide search, line wrapping, and copying |
| `priv/docs/snippets/` | Canonical displayed code, also executed by tutorial tests |
| `src/zev_docs_catalog.erl` | Page catalog, navigation, and table of contents |
| `src/zev_docs_page.erl` | Documentation page handler |
| `assets/tailwind.css` and `assets/docs-prose.css` | Tailwind theme and documentation typography |
| `test/` | Site, navigation, rendering, and request-flow checks |

All guides and navigation work without JavaScript. Press `/` or choose
**Search guides** to search the catalog locally by title, group, URL name,
description, or headings listed under **On this page**. Use the arrow keys and
Enter to open a result or Esc to close the search. **Wrap** appears on examples
with long lines. **Copy** puts the original text on the clipboard when the
browser allows it.

The website serves guides and a `/health` endpoint. Build the examples in your
own project with the complete, tested code in the guides. The repository keeps
one small [Hello verification app](../../examples/hello/README.md).

For authoring and verification, follow [documentation maintenance](../contributing/documentation.md).

## Export for static hosting

The documentation export command runs from this repository checkout. Use the
checkout's matching libraries; it is not an installed `zev` CLI command.
From the repository root, with Erlang/OTP 28+ and rebar3:

```sh
escript docs/site/bin/static export
escript docs/site/bin/static preview
```

Open `http://127.0.0.1:8000/`, then follow a guide and refresh it. Stop the file
server with Ctrl-C (then `a` if the Erlang break menu appears). The export command
compiles the application (including Tailwind),
renders every catalog page through the existing page/layout pipeline, and copies
the prepared static assets. It starts no documentation listener or application
workers. Erlang and the compiler are build-time requirements only; the output
needs an ordinary static file server.

The preview composes `zev_assets`, `zev_web`, and `zev_cowboy` to serve only the
exported files, including directory indexes and slash redirects. It does not
render documentation pages or start the docs application. It uses the prefix
from the artifact inventory and the libraries compiled by the export command;
it does not rebuild the application. `--port` overrides its default port 8000.

The docs adapter passes its catalog paths to `zev:export/3`, which prepares the
application and its assets once and uses the independent `zev_static` library.
Read the [static-export guide](http://localhost:8080/docs/static-export) to export
your own application or supply a renderer directly.

The output contains `index.html`, `docs/SLUG/index.html`, `static/`, `.nojekyll`,
and `zev-static.json` (the page/asset inventory). Generated public guide links
end in `/` so nested visits and refreshes work without rewrite rules. Displayed
code is preserved, and guide links lead to instructions for building your own app.

For a project site hosted beneath `/zev/`, use a prefix without its final slash:

```sh
escript docs/site/bin/static export --prefix /zev --output _build/docs-preview/zev
escript docs/site/bin/static preview --output _build/docs-preview/zev
```

Open `http://127.0.0.1:8000/zev/` and a nested address such as
`http://127.0.0.1:8000/zev/docs/routing/`. The prefix changes public URLs, not the
artifact's directory structure: publish the **contents** of `docs-preview/zev`,
whose top level contains `index.html`. For a domain-root site, omit `--prefix`.

Every export checks missing pages, assets, and anchors in the generated HTML,
plus local CSS asset references. A failed export leaves the previous output
intact. Repeating the command replaces the previous export and removes stale
files; it refuses to replace an unrelated directory. Keep handwritten files out
of the generated directory. The docs adapter enumerates this catalog; the library
accepts any explicit page and asset list rather than crawling a site. Its initial
HTML support excludes constructs such as `srcset`; see the static-export guide
for the current boundaries.

## Publish the files to GitHub Pages

The public site is hosted from the `main` branch root of
[`hegyessy/zev-docs`](https://github.com/hegyessy/zev-docs). It contains only the
static export. Builds and tests run locally; publishing uses GitHub's built-in
Pages deployment with `.nojekyll`.

### Update the published site

From the framework repository root, clone the publication repository once:

```sh
git clone https://github.com/hegyessy/zev-docs.git ../zev-docs-public
```

For each update, use Erlang/OTP 28 and rebar3, then run these commands from the
framework repository root. Keep the publication checkout clean and use it only
for generated files: `rsync --delete` removes pages that are no longer exported.

```sh
git -C ../zev-docs-public pull --ff-only
escript scripts/check_docs
escript docs/site/bin/static test
escript docs/site/bin/static export --prefix /zev-docs
rsync -a --delete --exclude=.git _build/docs-static/ ../zev-docs-public/
git -C ../zev-docs-public diff --stat
git -C ../zev-docs-public add .
git -C ../zev-docs-public commit -m "Update Ze'ev documentation"
git -C ../zev-docs-public push origin main
```

The browser tests require the [browser test tools](../contributing/documentation.md#browser-test-tools).
After the Pages deployment finishes, open the [published site](https://hegyessy.github.io/zev-docs/),
visit a nested guide directly, refresh it, and check mobile navigation.

### Set up another publication repository

This walkthrough publishes prebuilt files in a separate repository, so the
framework source stays free of built pages. The exported documentation and its
displayed snippets will be public.

1. On GitHub, create an empty public repository named `zev-docs` in your account.
   Do not add a README or license during creation. From the framework repository
   root, build for that repository's project prefix and copy the output into a
   separate checkout (replace `YOUR_ACCOUNT`):

   ```sh
   escript docs/site/bin/static export --prefix /zev-docs
   git clone git@github.com:YOUR_ACCOUNT/zev-docs.git ../zev-docs-public
   cp -R _build/docs-static/. ../zev-docs-public/
   cd ../zev-docs-public
   git switch -c main
   git add .
   git commit -m "Publish Ze'ev documentation"
   git push -u origin main
   ```

2. In that repository's **Settings → Pages**, select **Deploy from a branch**,
   then branch **main** and folder **/ (root)**, and save. The included
   `.nojekyll` preserves the prebuilt files without Jekyll processing.
3. Wait for GitHub's Pages deployment to finish. Open the URL shown in Settings,
   normally `https://YOUR_ACCOUNT.github.io/zev-docs/`. Follow the routing guide,
   refresh its nested URL, check mobile navigation, and follow the link to try
   the guides locally.

Use the actual repository name as the prefix. For a user/organization site or
a custom domain serving at its root, rebuild without a prefix. If you later use
an Actions deployment, upload the generated directory as the Pages artifact,
with `index.html` at its top level. The exporter does not configure Pages or
publish anything automatically.

See GitHub's [static-site publishing instructions](https://docs.github.com/en/pages/getting-started-with-github-pages/creating-a-github-pages-site)
and [custom workflow requirements](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages).

## Updating an existing checkout

If an old build still points to the previous example folders, delete the generated
`_build/` directory from the repository root before rebuilding. The source files
and saved example data do not need to change.
