# Optional asset manifests and deployment retention

2026-10-08 implementation update: the optional `zev_asset_manifest` package,
bundle adapter, and copyable persistent-filesystem recipe now implement this
contract. See the [current user guide](http://localhost:8080/docs/asset-manifests). The proposal and
prototype evidence below are retained as design history; the repository no longer
maintains the recipe. Current code uses the
`asset_manifest => #{file => Path, base => Base}` setting (`base` defaults to the
local static prefix). While enabled, the checked asset helper resolves only
manifest aliases. The historical recipe had one trusted shared filesystem authority and
failed concurrent operations closed with a retryable lock error; it was not a
distributed object-store deployment service. Active/rollback pins must cover
every still-serving node. Verification rejects the configured static root and
build descendants if symlinked; Rebar's application-path ancestors remain trusted.

2026-10-05 · Proposed contract. This document and its
prototype do not add a public API or change serving behavior. The implementation
should follow review of this contract. Automatic revalidation/gzip and
the simpler one-output CSS recipe are separate.

## The scenario

A reader opens a notes page, then leaves that tab open while a new version is
published. Later they open a panel whose JavaScript has not downloaded yet. The
old page must still load its original JavaScript and images. If the deployment is
rolled back, new page requests must once again refer to that complete old build.

A **manifest** maps stable names used by templates to built files. A **fingerprint**
identifies content in a URL. The proposal fingerprints a complete build as well
as letting the processor name individual outputs. A build namespace is the URL
folder reserved for one complete build. Files and the links between them form a
**dependency graph**. Ze’ev handles manifest validation,
URL lookup, and serving policy; a selected external processor owns parsing and
rewriting CSS/JavaScript dependencies. There is no framework minifier or bundler.

## Build format

Use a private `priv/asset-manifest.json` and a public directory of the form
`priv/static/<build-id>/`. The manifest never goes in the public directory.
Its structure is:

```json
{
  "version": 1,
  "build": "<64 lowercase hexadecimal SHA-256 characters>",
  "entries": {"app_css": "app-EXAMPLE.css", "app_js": "app-EXAMPLE.js"},
  "files": {
    "app-EXAMPLE.css": {"sha256": "<SHA-256 of identity bytes>", "bytes": 123},
    "app-EXAMPLE.js": {"sha256": "<SHA-256 of identity bytes>", "bytes": 456}
  }
}
```

The example is structural, not a valid manifest to copy. Real `files` include every
published output: entry files, shared/dynamic chunks, images, fonts, and any other
processor-emitted public artifacts. **Identity bytes** means the original file
before HTTP compression. Entry aliases use lowercase letters, digits, and
underscores, starting with a letter; templates can use `app_css` without treating
a filename's dot as a nested lookup.

The build ID is SHA-256 over compact UTF-8 JSON of this ordered array:

```text
[1, [[alias, output_path], ...], [[output_path, sha256, byte_count], ...]]
```

Sort aliases and output paths in ASCII byte order; use lowercase hexadecimal
hashes, integer byte counts, and no whitespace. Paths and aliases are restricted
to ASCII, so this does not depend on locale or Unicode normalization. The build
field itself is excluded. The prototype implements this exact calculation.

This avoids putting the build ID inside the files being hashed: files contain
relative references, and the hosting prefix is added only to the entry URL.
Changing any output or entry mapping changes the build namespace. Unchanged files
therefore get new URLs across builds too; this first design prioritizes a complete,
easy-to-retain graph over cross-build browser-cache reuse. Storage deduplication can
be internal to the host without changing public URLs.

## Validation and library boundary

Propose an optional, independent `zev_asset_manifest` library with only OTP
runtime dependencies. Its small interface decodes a manifest, exposes its file
index for serving/publishing adapters, and resolves an entry alias against an
explicit URL base. It performs no network requests or file serving. Missing aliases
are errors; never concatenate an unknown name or silently fall back to a mutable URL.

The first implementation must reject unsupported versions, unknown/duplicate JSON
fields, invalid types, invalid hashes/counts, missing entry targets, and a mismatched
build ID. Bound input to 1 MiB, 4,096 files, and 256 entry aliases. File paths must be
relative slash-separated ASCII names using letters, digits, underscores, hyphens,
and dots. Reject hidden/dot segments, backslashes, empty segments, traversal,
percent escapes, query strings, and fragments. This matches the built-in public
file model. Do not follow filesystem symlinks when verifying/publishing files.

The bundle gets one optional manifest setting, separate from enabling the built-in
static server. It prepares `assets.urls` in the same resource snapshot as templates
and static handlers. With `app_css` declared, a layout can use
`{{assets.urls.app_css}}`; `assets.prefix` and plain files remain available. The
manifest can also supply URLs while `static` is disabled for external hosting.
The exact setting/function spellings should be finalized with the library review;
the format and observable failure behavior above are the contract.

Before a local snapshot becomes active, compare the listed sizes/hashes with the
actual loaded file bodies and require every file to exist. A failure preserves
the complete prior snapshot during reload and fails a fresh startup. For external
hosting, the deployment job performs this byte verification; the application
validates the private manifest but does not fetch every externally hosted file at startup.

The URL base may be an absolute path such as `/static` or `/nested/assets`, or an
explicit HTTPS base such as `https://assets.example.com/static`. Reject query,
fragment, credentials, and ambiguous separators in the base; allow loopback HTTP
for development. The URL is `base/build/output_path`. No rebuild is needed when
changing only the base.

## The initial processor adapter

Use pinned esbuild 0.28.2 for the first adapter, shared with the optional CSS recipe.
Enable ESM (browser JavaScript modules), splitting, hashed entry/chunk/asset names,
relative file references, and metadata output. Disable public source maps initially.
Map entry points and their `cssBundle` output from the metadata; do not infer CSS
names from JavaScript names. Consult the [esbuild API](https://esbuild.github.io/api/).

Keep **all JavaScript entries and chunks in the same output directory**; images
and fonts can be under `media/`. At a JavaScript use site, resolve an imported
file-loader URL with `new URL(importedPath, import.meta.url)`. The latter is the
executing module's URL. CSS `url()` remains relative to the generated stylesheet.
The adapter must validate its output layout and reject unsupported layouts.

This restriction came from an actual probe: with `chunks/[name]-[hash]`, esbuild
hoisted a shared image string into a chunk as `../media/icon-<hash>.svg`. Resolving
that string against the entry module's URL escaped the build directory. The flat
JavaScript layout made the same expression correct in both entry and lazy chunk.
Do not claim arbitrary esbuild output layouts work merely because a manifest exists.

Let the processor resolve static imports, CSS `@import`, CSS asset URLs, and chunk
references. Verify that its declared local output dependencies are in the manifest.
An image-only edit must change dependent CSS and JavaScript fingerprints. Hand-built
runtime strings, API-returned media URLs, and external assets are outside this
managed graph; document that boundary instead of attempting regex rewriting.

## Publish, activate, retain, retire

A **pin** records that a build must not be deleted. Keep these records with your
deployment state, shared by every publishing process.

| Stage | Required behavior |
| --- | --- |
| Build | Use pinned tools and a temporary directory outside the public tree; produce/validate the complete graph and private manifest. |
| Publish | Upload every file beneath its new build namespace, then verify byte counts/hashes. Existing objects must have identical identity bytes or publication fails. Never overwrite a URL with different content. |
| Activate | Only after complete publication, atomically select the application/templates/private manifest together. A failed upload or manifest validation keeps the previous selection. |
| Retain | Pin every active build and every build eligible for rollback. An old tab can request a previously unused chunk from its original namespace. |
| Roll back | Verify the old build still exists, then switch the application/manifest selection together. Keep the newer graph too for tabs that already loaded it. |
| Retire | Start the retention clock only when a build is neither active nor rollback-eligible anywhere. Delete only after the promised old-page/cache window has elapsed. |

Use persistent storage or an external static host for retained builds. A packaged
app may include its current build for development and single-version serving;
loading every historical build into Ze’ev's 16 MiB in-memory budget is not the
production retention mechanism. The first production recipe should use external
static hosting. Cross-origin module scripts/fonts need the host's public CORS
headers (permission for browsers to fetch these public files from another origin),
and the page's browser policy must permit that asset origin.

Retention must be explicit. Let **H** be the maximum period an old HTML response
can still be served from caches, and **P** the supported lifetime of an already-open
page. Keep a retired build for at least **H + P** after its last active/rollback pin
is removed. Rolling nodes extend the active pin until the last one stops emitting
that manifest. Reactivating a build cancels retirement; start a new clock when it
retires again. An example policy is 24-hour HTML caching, seven-day open-page support,
and a separately pinned seven-day rollback window. These are example application
choices, not hidden framework defaults. With unbounded old-page support, do not
collect referenced builds.

The cleanup job must use an authoritative deployment registry and coordinate
with activation/rollback; a stale process's local list is insufficient. Give pending
publications leases (temporary pins with expiry), clean aborted uploads separately, mark candidates before
sweeping, and recheck pins under the same coordination mechanism before deleting.
Never infer retention from which files were accessed recently.

## HTTP and failure semantics

Only validated namespace files get `public, max-age=31536000, immutable`. Mutable
aliases and ordinary static files keep revalidation. There is no redirect from an
old fingerprint to a newer file. **Immutable** promises stable content at that URL;
it is not a storage-retention policy or a guarantee that an evicted client will
never request it again. Content outside the declared retention window may be gone.
See [immutable caching](https://www.rfc-editor.org/rfc/rfc8246.html).

Keep the asset server's MIME handling, encoding negotiation, representation-specific
ETags, GET/HEAD behavior, and body budget. The manifest indexes identity bytes;
gzip/Brotli copies have their own validators and must decode to those bytes. Disable
host transformations that change the underlying file, such as an additional minifier.
Never cache missing/incomplete publication responses as successful immutable assets.

## Evidence and implementation gates

The executable [prototype](../../tools/browser/asset_fingerprints_investigation.ts) passed
on 2026-10-05 using esbuild 0.28.2 and Playwright 1.63.0, Chromium and WebKit:

- Repeated builds in different working directories produced identical manifests.
- An isolated image edit changed dependent CSS and JavaScript names.
- `/static` and `/nested/assets` worked from pages on a separate origin, including
  CSS backgrounds, module-imported images, and shared/dynamic chunks.
- An old page loaded its first lazy chunk after the next build was activated.
- Incomplete files, stale hashes, and an invalid entry target prevented activation;
  rollback restored old entry URLs while both graphs remained available.

Reproduce from the framework root with the pinned Deno tools:

```sh
cd tools/browser
deno install --frozen
deno task browsers
deno task fingerprints
```

The port uses `Deno.serve` for its two HTTP origins and Web Crypto for SHA-256;
Playwright 1.63.0 and esbuild 0.28.2 are pinned in `tools/browser/deno.lock`.
`esbuild.stop()` closes the compiler service when the investigation finishes.
Set `ZEV_TEST_BROWSERS=chromium` for a single-engine diagnostic run;
the default remains Chromium and WebKit.

Install Chromium/WebKit for that Playwright version first; set
`PLAYWRIGHT_BROWSERS_PATH` if using a separate browser cache. The fixture uses local
HTTP servers and in-memory publication state, not a deployed CDN or Ze’ev adapter.
It is evidence for the layout/contract, not production validation of a manifest
parser, filesystem publisher, retention cleanup, security policy, or real font files.

After contract review, implement the pure manifest library and bundle adapter with
strict parser/path/limit tests, local snapshot failure/recovery, real font/module
loading, generated-app/relocated-release checks, and standalone-library consumption.
Then supply a concrete external-host deployment recipe proving failed publication,
concurrent activation/rollback, retention expiry, and recovery. Keep ordinary apps
and the single-output CSS recipe independent of this optional integration.
