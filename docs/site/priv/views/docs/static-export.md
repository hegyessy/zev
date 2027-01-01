Export your public pages and journal as HTML and assets that visitors can open without Erlang running, then publish those files on GitHub Pages.

Keep every framework dependency, including `zev_cli`, `zev_dev` and optional packages, on the same version. The optional `zev_static` library requires [OTP](/docs/glossary#otp) 28+.

## Export an application {#application}

Start with your generated `fieldnotes/` app from [Your first app](/docs/getting-started). From that app folder, install the exporter and compile:

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes/</div><pre tabindex="0"><code>bin/zev add export --dry-run
bin/zev add export
rebar3 compile
rebar3 shell --start-clean</code></pre></div>

The preview lists changes; setup adds only `zev_static` to your dependencies and runtime application list. `--start-clean` opens a shell without starting the app. In that Erlang shell, export the home page:

<div class="code-block"><div class="code-label">Erlang shell · fieldnotes/</div><pre tabindex="0"><code>zev:export(fieldnotes, "_build/public", #{
    pages => [~"/"],
    prefix => ~"/fieldnotes"
}).</code></pre></div>

Expect a [map](/docs/glossary#map) listing exported files and `_build/public/` containing `index.html`, your configured static files, `.nojekyll` and `zev-static.json`. Exit with `q().`. Add other public pages to `pages`, for example `[~"/", ~"/about"]` after you have created an `/about` route. Patterns such as `/notes/:slug` cannot enumerate pages; list their concrete paths.

Choose the prefix, the address part before your page paths. A project at `https://USER.github.io/REPO/` needs `/REPO`; this example uses `/fieldnotes`. For a user or organization repository named `USER.github.io`, or a custom domain serving at its root, omit `prefix`. It changes links, not folders.

Export prepares routes, views, content and assets once and renders anonymous GET requests through your application middleware. It starts no listener, application workers or database services. If a public page reads a database, prepare that dependency yourself before exporting. Every selected path must return a normal `200` response; a missing page, redirect or handler failure stops the build and identifies its path.

Configured prefixed, root and included [static assets](/docs/static-assets) are included automatically. A project published under `/fieldnotes` serves its exported robots file at `/fieldnotes/robots.txt`. Origin-root `/robots.txt` or `/.well-known/` files require publishing at the domain root or configuring the host separately. The static host owns Content-Type and caching headers.

## Include a content collection {#collections}

In `fieldnotes/`, follow [Content collections](/docs/content-collections#add) to generate the `posts` journal at `/journal`. After compiling, open `rebar3 shell --start-clean` and run:

@snippet static_export_app "Erlang shell · fieldnotes/"

This adds the declared listing, published articles and adjacent CSS/images from the same prepared collection. Drafts and their assets stay out. Expect `journal/index.html`, `journal/field-notes/index.html` and its adjacent files alongside the home page. Changing `content.posts.path` moves the exported addresses too. `pages => []` is valid when you want only the selected collections and configured assets.

Only aliases declared under the app's `content` setting can be selected this way. Explicitly composed engines and protected route groups remain application-owned; no route crawler discovers private records. Include every page linked by your exported HTML, or remove that link from the export layout. Missing local destinations fail validation instead of producing broken navigation.

## Use the independent library {#library}

For a separate renderer or a site without a `zev_app` module, use `zev_static` directly. It stays independent of the application bundle. With that library available, create `src/fieldnotes_export.erl`:

@snippet static_export "src/fieldnotes_export.erl"

From your app root, run `rebar3 compile`, then `rebar3 shell --start-clean`. Call `fieldnotes_export:build("_build/public").` Expect a map listing files and a folder containing `index.html`, `about/index.html`, `site.css` and `.nojekyll`. This example supplies its own page and asset bytes. For domain-root hosting, omit the final options map from `zev_static:export`, calling its three-argument version. Exit with `q().`.

## Publish and check the files {#output}

Use your own public GitHub repository named `fieldnotes`, creating it if needed. For first publication, put the generated files on `gh-pages`, a separate Git branch for the published site. From your app root, replace `USER` with your GitHub account name and run (the sibling folder `fieldnotes-pages` must not exist yet):

<div class="code-block terminal"><div class="code-label">Terminal · your app root, then separate publishing checkout</div><pre tabindex="0"><code>git clone --no-checkout https://github.com/USER/fieldnotes.git ../fieldnotes-pages
git -C ../fieldnotes-pages switch --orphan gh-pages
cp -R _build/public/. ../fieldnotes-pages/
cd ../fieldnotes-pages
git add .
git commit -m "Publish Fieldnotes site"
git push -u origin gh-pages</code></pre></div>

Expect the `gh-pages` branch on GitHub to contain `index.html` at the top level, not inside `public/`. The copy includes `.nojekyll`, which tells GitHub to serve your files without its Jekyll site generator.

In your repository’s **Settings → Pages**, select **Deploy from a branch**, **gh-pages**, and **/ (root)**, then save. After deployment, open `https://USER.github.io/fieldnotes/`, refresh a nested page you exported, such as `/fieldnotes/journal/field-notes/` for the journal or `/fieldnotes/about/` for the independent example. Both the home page and nested address should load. For updates, replace the branch’s published files with a fresh export, then commit and push again.

Alternatively, automate the build and publication with a [GitHub Actions workflow](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site#publishing-with-a-custom-github-actions-workflow).

## Current boundaries {#limits}

Use concrete paths such as `/about` with English letters, digits, underscores, hyphens, `@`, and dots within names. Percent-escaped paths, including Unicode article slugs, are not supported by the exporter even when the live collection serves them. Two paths that differ only in letter case, such as `/About` and `/about`, cannot be exported together, because many hosts store them as one file. Keep CSS in separate files with relative asset references: CSS destinations are checked but not rewritten for a hosting prefix. Inline styles, `base` and `srcset` are unsupported, and each `id` may appear once on a page; the error for any of these names the address of the page at fault, such as `/fieldnotes/about/`. An asset whose name ends in `.html` or `.htm`, such as a static `404.html`, has its local links rewritten for the prefix and checked like a page's. Unlike a page, it may keep its own `<style>` element and `style` attributes, so a self-contained error page exports as written. Addresses inside those styles are not rewritten or checked: use relative ones, or test the page under your hosting prefix.

Application export rejects session-enabled configurations and asset manifests. For a deliberately public subset, you can pass `overrides => #{sessions => false}`; middleware still runs, so handlers requiring sessions still fail. Export never signs in or bypasses access checks. Cookies, session effects, streaming and encoded response bodies are unsupported. Select only pages intended for public access; a static host cannot enforce the original application's authorization.

Export into a folder that does not exist yet, an empty folder, or a previous export. Any other folder is refused with `{not_a_previous_export, Path}` and left untouched, so the exporter never deletes files it did not write. Build and link validation failures preserve the previous output. A successful rebuild replaces it, removing stale files; keep handwritten files elsewhere. Exports do not run JavaScript, submit forms, check external links or publish automatically. Use `h(zev, export, 3).` and `h(zev_static, export, 4).` in the Erlang shell for the full API contracts.
