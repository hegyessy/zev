# Routing scope and follow-up design

The four points are:

1. Add route introspection first, including generated static routes, and a useful
   `zev routes` command.
2. Document precedence, method mismatch, decoding, and trailing-slash significance
   alongside that work.
3. Explore wildcards through a concrete subtree handler. Decide capture and
   mounting semantics before implementation.
4. Consider simple path-generation helpers that centralize paths and encode
   parameters correctly. Defer compiler-level verification.

Grouping was deferred in the original 2026-10-05 scope; the explicit-action
and middleware-composition decision below supersedes that deferral.
Content's slash redirect remains local. Constraints, regex routes, optional
segments, format suffixes, and host matching stay outside the core router.
The current developer reference lives in the documentation site's
[routing guide](http://localhost:8080/docs/routing#limits).

## First implementation: route inventories

Source-only, not published in alpha.8:

- `zev_router:routes(Router)` returns explicit `{Method, Pattern, Target}`
  declarations from a compiled router. It reconstructs patterns using each
  method's parameter names, preserving arbitrary targets. The trie remains the
  only stored representation.
- `zev_web:routes(Declarations)` validates and returns method/path maps. It uses
  the same route compiler as request handling. A compiled web app remains an
  ordinary handler function; inspecting it requires its declarations.
- `zev:routes(Module, Overrides)` assembles the app's declarations and static
  files through the same assembly helper as compilation. `zev:routes(Module)`
  uses the app's normal configuration.
- `zev routes` compiles the selected project, then evaluates the inventory in a
  fresh VM with the project's compiled dependencies. It works from app
  subdirectories and shared build roots. It lists methods and patterns, without
  guessing page/action names from handler closures.

Inventories sort by pattern then method. They contain explicit methods; HEAD
fallback and automatic OPTIONS are explained separately. The APIs preserve path
binaries; the CLI prints Unicode and percent-escapes non-UTF-8 bytes. They evaluate
configuration and route callbacks and load static files with the existing
filtering and size budget. They prepare no renderer resources and start no app
workers or listener. App callbacks must themselves be usable without workers.
Inventories reflect inspected source and files, rather than a running site's
earlier snapshot. Invalid declarations and static-route collisions remain errors.

## Wildcard exploration: job-owned export files

**Decision, 2026-12-29.
Defer wildcard routing.** One handler and two route patterns already serve
both requested layouts for jobs created after startup. A wildcard would remove
the need to predict directory depth. Revisit when an application needs to
preserve arbitrary nested download URLs. The example models a proposed export job.
Prepared static files already support nested paths.

### Try the export

From the repository root with OTP 28, run
[`export_downloads.erl`](../../scripts/fixtures/export_downloads.erl) in memory
without a listener. Expect `Export download checks passed.`

```sh
OUT="$(mktemp -d)"
erlc -o "$OUT" apps/zev_http/src/*.erl apps/zev_router/src/zev_router.erl \
    apps/zev_web/src/zev_web.erl scripts/fixtures/export_downloads.erl
erl -noshell -pa "$OUT" -s export_downloads run -s init stop
```

The fixture compiles the app once. A request for `summary.csv` returns 404.
The job then publishes a manifest, a map from lists of filename pieces to
file bytes, in an Erlang in-memory table (ETS). The same request succeeds.
Both download patterns use the same function.

```erlang
Download = fun(#{params := Params} = Ctx) ->
    serve(Jobs, zev_http:param(~"job", Ctx), pieces(Params))
end,
[{get, ~"/exports/:job/:file", Download},
 {get, ~"/exports/:job/:year/:month/:file", Download}].
```

`pieces/1` has one clause per depth. Adding `oct/report.csv` to the manifest
alone leaves it unreachable. It needs a two-segment route and another clause.
If the URL need not reflect folders, a file ID in `:file` also works at any
storage depth.

### What a wildcard would change

For comparison only, suppose the router could supply the remaining pieces
in a separate context field. This declaration would replace both download
patterns and `pieces/1`. The overview and retry routes stay.

```erlang
%% Hypothetical declaration. *file is literal in today's router.
{get, ~"/exports/:job/*file", fun(#{captures := #{~"file" := Pieces}} = Ctx) ->
    serve(Jobs, zev_http:param(~"job", Ctx), Pieces)
end}
```

A list such as `[~"2026", ~"oct", ~"report.csv"]` preserves boundaries and
keys the manifest directly. Keeping it separate leaves `params` and
`zev_http:param/2` binary-only. Either way, `serve/3` checks the exact key
within the requested job. It never decodes again or opens a visitor-supplied
path. The fixture models a single user. A real app must check the visitor's
access to the job before exposing its status or files.

### Request results

Append each suffix to `/exports/job_42` after publication. The current column
uses the runnable fixture. The last column predicts the hypothetical change.

| Method and suffix | Current | With wildcard |
| --- | --- | --- |
| GET, no suffix | 200, explicit overview shows Ready | Same, no empty capture |
| GET `/summary.csv` | 200, summary | Same, one piece |
| GET `/2026/oct/report.csv` | 200, report | Same, three pieces |
| GET `/oct/report.csv` | 404, no matching depth | 200, two pieces |
| GET `/absent.csv` | 404, missing entry | Same |
| GET `/`, `/summary.csv/`, `/2026//report.csv` | 404 | Same, no empty pieces |
| GET `/%2F`, `/%5C`, `/.`, `/%2e%2e`, `/%`, `/%GG`, `/%00` | 400 before dispatch | Same |
| GET `/%252F` | 200, literal key `%2F` | Same |
| GET `/retry` | 405, Allow `OPTIONS, POST` | Same, literal POST route wins |
| POST `/summary.csv` | 405, Allow `GET, HEAD, OPTIONS` | Same |
| OPTIONS `/summary.csv` | 204, Allow `GET, HEAD, OPTIONS` | Same |
| HEAD `/summary.csv` | 200 via GET | Same |

### Constraints if revisited

- Decode each segment once before selection. Keep current size limits and
  reject encoded separators, dot segments, malformed escapes and control bytes.
  Require one or more nonempty pieces. Never trim or collapse slashes.
- Allow one terminal capture only. Reject duplicate names and duplicate
  method/path shapes even when capture names differ.
- Try literal, then named segment, then wildcard at each branch. Backtrack
  only if the branch cannot finish the path. For example, a named
  `:year/index` would win for `2026/index` but yield to the wildcard for
  `2026/oct/report.csv`. Select the method only after the path wins, even
  for missing manifest entries. A method mismatch cannot reopen the search.
- Preserve existing binary declarations. `*file` already names a literal
  segment and `%2Afile` reaches it. Declarations reject percent escapes, so
  encoding the star in a declaration cannot disambiguate it. Use an explicit
  opt-in declaration form if implemented. The shorthand above would otherwise
  silently broaden existing routes.

Mounting an admin app under `/admin` is a separate decision. Forwarding to a
child requires defining its remaining path, original path and query, outer
captures, middleware order, and whether child 404/405 results are final.
Capturing a filename does none of that.

## Path-generation exploration

Start with an application function for a frequently repeated route, such as
`member_path(Id)`, and tests that send its generated path through the router.
Decide what a reusable library helper simplifies before introducing route names
or a registry. The docs catalog already centralizes guide paths, and its tests
check that internal links resolve.

Any helper must encode a decoded parameter as one segment exactly once. Candidate
test cases include spaces, plus signs, percent signs, query/fragment markers,
Unicode, empty values, dot segments, slashes, and backslashes. A parameter `%2F`
must become `%252F`; a parameter containing `/` cannot be made valid just by
encoding it because today's router rejects encoded slashes.

Generating a syntactically valid URL does not guarantee the intended handler.
For a member route `/members/:id` plus a literal `/members/new`, generating an ID
of `new` reaches the literal route. Choose whether helpers promise only path
construction or also verify method/target selection. Dynamic named-route lookup
is an ordinary runtime function, not incompatible with the framework philosophy.
Compiler macros, parse transforms, and verification of arbitrary Mustache links
remain outside this scope.

Points 3 and 4 are design work at this stage. No wildcard, mounting, named-route,
or path-generation API is introduced by the inventory implementation.

## Path helper prototype: practical stories

Historical prototype findings; the supported scope below supersedes
the adoption question at the end of this section.

The maintainer proposed exporting the existing docs to GitHub Pages.
The user story is: build with Ze'ev, export the same guides, and have navigation,
nested pages, images, and styles work without running Erlang on the host.
Path helpers support public page/asset links under a project prefix such as
`/zev/`; static-file layout, direct visits/refreshes, server-dependent examples,
and deployment remain export work. This does not establish a wildcard requirement.

The original source-only prototype used ordinary application
functions before adopting a public library API. The public path helper tests now
cover that API.
A shared profile pattern supplies route registration, template link data, and a
post-save redirect. Changing the section from `/members` to `/people` changes all
three. A prefix changes both route declarations and public links in the live
demo. For export, the internal render path can stay unchanged while public links
carry the prefix; tests check every real docs catalog entry.

The helper encodes decoded binary segments exactly once and rejects values that
cannot round-trip under the current router contract. It compiles a small router
per call to reuse validation. This is an experiment, not a performance-reviewed
library implementation. It verifies construction against its own declaration,
not method/target selection against the complete application table. The demo
explicitly reserves the member ID `new` because it would select the form page.

Next, assess whether sharing these definitions and encoding rules removes enough
application code to justify a small public helper. A named-route registry and
compiler verification remain deferred. The prototype does not migrate the
documentation site's existing hardcoded links or produce an exported site.

## Supported path helpers: agreed scope

Approved on 2026-10-05, following the verified prototype:

1. Share one address definition between registration, links, forms, and redirects.
2. Supply decoded binary identifiers; encode each segment once and reject values
   the router cannot accept, with clear errors.
3. Support the domain root or a literal hosting prefix such as `/zev`, including
   asset paths. Static export is separate.
4. Promise construction, not method/target selection in an application's complete
   route table. The application reserves business IDs such as `new`.

The public surface belongs in the independently usable, OTP-only `zev_router`:
`path(Pattern, Params)`, `path(Prefix, Pattern, Params)`, and
`prefix(Prefix, Pattern)`. It is source-only until the next coordinated release.
Route compilation and construction share the existing declaration parser; the
public helper does not compile a routing tree for every link. It encodes literal
segments as well as parameter values, retains meaningful slashes, and prevents
browser network-path references beginning with `//`.

Keep application-specific helpers, such as `member_path(Id)`, in the application.
Do not add a route-name registry, compiler checks, wildcard/mounting semantics,
or exporter in this scope. The example and guide exercise the same public helper
in standalone consumers, live link/form/redirect workflows, and prefixed docs
catalog paths.

## Explicit actions and middleware composition

Accepted on 2026-10-18, source-only until the next
coordinated release. Protected resource pages demonstrated two repeated tasks:
choosing an operation by inspecting a route path, and repeating browser/auth
middleware alongside every endpoint.

`zev_view:page(Module, Action)` selects a trusted exported one-argument action,
validated together with `render/1` when declaring routes. It uses the existing
page result, layout, and response handling. Existing method pages and ordinary
response functions remain useful. Resource generation emits the individual
index, new, show, edit, create, update, and optional delete declarations.

`zev_web:group(Middleware, Routes)` is a pure list transformation over existing
three- and four-element web declarations. It prepends the shared middleware to
route-local middleware, leaving paths, methods, handlers, and route validation
unchanged. Nested composition retains outer-before-inner execution after route
matching. The canonical private-record app keeps home/login public, shares
browser/auth checks, assigns stores only on resource routes, and keeps logout
as an ordinary function without opening the database.

A separate resource-expansion API was evaluated and deferred: explicit action
tuples plus middleware composition remove the demonstrated repetition while
leaving every endpoint visible. This adds no registry, inferred operations,
path prefix, mounting semantics, or automatic source rewrite of computed lists.
Generators require `--no-route` for grouped/concatenated/computed source and
print the declarations for manual registration. Existing database wiring stays
explicit through `--manual-database`; schema changes remain application-owned.
