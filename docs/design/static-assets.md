# Static assets: investigation and proposed scope

2026-10-04.
This is a proposal, not shipped behavior. The [current developer guide](../site/priv/views/docs/static-assets.md)
describes what applications can use today.

## Start with the serving basics

A small site should keep its existing workflow: put CSS, JavaScript, images, and
fonts in `priv/static/`, reference them in templates, and run `zev server` or
`zev release`. No asset configuration or extra toolchain should be necessary.

The first implementation should add **revalidation** (asking whether a saved file
is still current) and **gzip** (a smaller representation of the same file for
transfer). Keep stable URLs and the current in-memory serving model. Leave
minification, bundling, language conversion, and image optimization to optional
tools that produce browser-ready files.

Current `zev_assets:routes/1` loads public files once and creates GET handlers;
the router also matches HEAD, and Cowboy suppresses its body. A resource reload
atomically replaces the compiled snapshot, preserving the previous one on failure.
There is already a custom prefix, a 16 MiB source-file limit, and template access
through `assets.prefix`. `zev release` delegates to `rebar3 as prod release`.
These are suitable foundations; another pipeline or package is not needed yet.

## Caching without stale development files

Use `Cache-Control: no-cache` and a content-derived ETag for both development and
production stable URLs. An **ETag** identifies a particular representation's
bytes. Despite its name, `no-cache` permits storage but requires validation before
reuse; it does not mean `no-store`. An unchanged file can return **304 Not Modified**
with no body, while an edit produces a new tag and full response. This follows
[HTTP caching](https://www.rfc-editor.org/rfc/rfc9111.html#section-5.2.2.4).

One policy avoids an environment switch and permits immediate edits even with
file watching disabled and a manual reload. Compute hashes when loading files,
never per request. Prefer ETag alone initially: release extraction timestamps and
same-second edits make Last-Modified less useful. Do not advertise Last-Modified
until its date-based conditions are implemented.

Choose the representation before evaluating conditions. Give identity (the
uncompressed file) and gzip distinct strong tags, as required for distinct bytes.
Parse tag lists and wildcards; use weak comparison for If-None-Match and strong
comparison for If-Match. Respect precondition order, including 412 for a failed
If-Match. See [HTTP validators](https://www.rfc-editor.org/rfc/rfc9110.html#section-8.8.3.3)
and [preconditions](https://www.rfc-editor.org/rfc/rfc9110.html#section-13).

This saves repeated bodies, but still makes a network round trip. Stable URLs also
cannot guarantee that an old page gets its original assets during a deployment.
Keep changes compatible across rolling releases until versioned assets are added.

## Compression without request-time work

| Approach | Benefit | Cost / recommendation |
| --- | --- | --- |
| Gzip once at asset load using OTP zlib | No new dependency or build step; requests reuse bytes | Retained memory and a little startup/reload work; recommended first |
| Gzip on every request | No retained compressed copy | Repeats CPU work for identical public bytes; not the default |
| Build-time gzip/Brotli sidecars | No compression at startup; Brotli can save more bytes | Build tooling, stale-pair validation, packaging, and extra storage; later |
| Proxy/static host compression | Offloads serving and can cache near visitors | Separate deployment configuration; useful for larger sites |

Start with text formats of at least 1 KiB, keeping gzip only if it saves at least
5%. Those are proposed conservative thresholds, not tuned universal optima. Skip
PNG, JPEG, WebP, WOFF2, and other already compressed formats. WOFF2 itself uses
[Brotli compression](https://www.w3.org/TR/WOFF2/). Our CSS and JS saved 71% and 64%
with gzip; the tested font grew. Small SVGs also work unchanged.

Keep `static.max_bytes` as a hard asset-body budget: validate all original files
first, then add beneficial gzip copies only while room remains. Never reject an
otherwise valid folder just because optional compression cannot fit. Count
retained variants, not just originals; document temporary preparation allocations
and old snapshots held by in-flight requests. This bounds payloads, not total VM
memory. Provide an explicit compression-off setting for deployments that offload
this work, without introducing a development/production matrix.

Negotiate Accept-Encoding, including quality weights, wildcards, explicit
exclusions, and identity. Send identity when the header is absent; return 406 if
every available representation is forbidden. Define malformed headers as 400.
Send Content-Encoding only for encoded bodies and merge `Vary: Accept-Encoding`
with existing Vary values on all negotiable responses, including 304. GET and HEAD
must select the same metadata; Cowboy continues to own Content-Length and body
suppression. See [content negotiation](https://www.rfc-editor.org/rfc/rfc9110.html#section-12.5.3).

Simply enabling Cowboy's compression stream handler is insufficient: the pinned
[Cowboy 2.19 implementation](https://github.com/ninenines/cowboy/blob/2.19.0/src/cowboy_compress_h.erl)
deliberately skips responses containing ETag. Keeping selection and validators
together in asset serving also avoids changing dynamic HTML and SSE behavior.
Reuse the existing Cowlib header parsers where applicable.

## Optional processing and release builds

Keep source inputs outside `priv/static/`; everything in that folder is public.
An optional app-owned script can run pinned tools, producing CSS/JS/images there.
Use existing [Rebar3 hooks](https://rebar3.org/docs/configuration/configuration/#hooks)
in the production profile, before compilation/package assembly. The release probe
verified clean builds, changed outputs on rebuild, failure propagation, and a
relocated packaged app. A failed command leaves any older release on disk;
deployment must require successful completion, not merely an existing directory.

Processing scripts should lock tool versions, build into a temporary output
directory, validate outputs, then replace their owned output directory. Repeated
clean builds with the same inputs should yield the same asset bytes. A missing
tool, nonzero exit, or missing expected output must fail the build with an
actionable message. Never silently package stale successful output. These are
requirements for the optional recipe, not guarantees provided by a generic hook.

No Ze'ev-specific manifest, build command, Node dependency, minifier, or Brotli
binding is needed for the first implementation. Plain assets continue to be
included as-is. Startup gzip means release builds need no new artifact format.

## Fingerprints and manifests: a separate enhancement

A **fingerprint** puts a content identifier in the URL, such as
`site-<hash>.css`. Then a browser can reuse it without contacting the server using
`public, max-age=31536000, immutable`; this is appropriate only when the URL's bytes
never change. See [immutable caching](https://www.rfc-editor.org/rfc/rfc8246.html).

A manifest maps a logical name to its built URL. Renaming files and adding a
template helper alone is insufficient: CSS `url()`/`@import`, JavaScript imports,
chunks, and source maps form a dependency graph. A changed font must update the
CSS reference and consequently the CSS fingerprint. Regex replacement is not a
reliable parser. Established tools already handle these relationships; for example,
[esbuild](https://esbuild.github.io/api/#asset-names) supports hashed output names,
a public path, and output metadata. Evaluate integration before writing our own.

A future contract needs manifest validation and missing-entry errors, template
lookup, relative references under a custom prefix, atomic publication, and a
retention policy. Upload new assets before pages refer to them; retain older
versions for the supported old-page, cached-HTML, rolling-deployment, and rollback
windows. A year-long cache header alone does not guarantee old URLs remain
available. Persistent storage or an external static host is generally a better
fit for retained versions than loading every release's assets into RAM.

## Serving boundaries

Keep in-memory serving for modest app folders. Asset binaries can be shared by
request processes; adding a variant still retains another payload. The sample
folder needs 53,166 bytes of originals and 4,879 more for qualifying CSS/JS gzip
copies. Compressing every file would retain another 41,795 bytes for little gain
on the image and font.

Large media, uploads, retained historical versions, range requests, and video
belong on a disk/static server or external object host/cache. A future disk adapter
could use sendfile (letting the OS send file bytes), but would need lifecycle,
path-safety, ranges, and validator design. Do not raise the default limit to imply
those workloads are supported.

## Implementation acceptance checks

| Area | Required evidence |
| --- | --- |
| Cache conditions | Initial 200; exact/weak/list/wildcard If-None-Match; If-Match and ordering; changed same-size/same-mtime bytes; 304 metadata and empty body; nonexistent files remain 404 |
| Encodings | Absent/empty header, gzip, unknown coding, weighted preferences, q=0, wildcards, forbidden identity, malformed input, no double encoding, distinct tags, merged Vary, skip small/incompressible files |
| Transport | Real-socket GET/HEAD parity for 200/304/412/406; correct length; gzip decode equals source; no effect on dynamic pages/SSE |
| Configuration | `/static` and custom/nested prefixes; static disabled; exact body-budget boundary; optional variants falling back to identity; startup failures remain clear |
| Development | Actual browser refresh after CSS/JS edits; replace body/tag/variant atomically; deletion, invalid files, failed reload retaining last good snapshot; no stale compiled output |
| Packaging | Clean generated app, standalone bundle consumer, `zev release`, relocated release serving correct bytes; successful and failed optional processor; repeated build byte equality |
| File types | Preserve current MIME types; cover browser module JS and commonly used font/image extensions explicitly |

## Documentation and follow-ups

Extend the existing static-assets guide with a real-world repeat visit and stylesheet
edit: DevTools shows 200, then 304, then 200 after the edit. Explain ETag, gzip, and
`no-cache` beside that example. Keep advanced caching, budgets, and hosting visible
in expandable explanations. Do not expose proposed configuration as available today.

The optional tooling guide should start with `zev new fieldnotes`, then add one
app-owned build script and show its expected output and failure. Keep canonical runnable examples in the
website snippets and verify them in generated applications.

Implementation follow-ups:

1. Automatic revalidation and bounded gzip.
2. Optional processing and release documentation.
3. Optional versioned-asset integration.
   Settle deployment retention before promising long-lived immutable caching.
