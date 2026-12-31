# Optional Erlang HTML and independent libraries

Use for `zev_html`, renderer interoperation, or apps without the `zev` bundle.

## Choose Erlang HTML deliberately

Follow the project's renderer choice. `zev_html` adds immutable trees,
constructors, and optional tag macros; page generators do not install it.

For a supported generated app, preview `zev add html --dry-run`, then run
`zev add html` and `bin/zev build`. With an older pinned CLI or standalone
project, add `zev_html` to `rebar.config` and `src/APP.app.src`'s `applications`. Align Ze'ev revisions; confirm the pin contains the package. Explain
required dependency changes within the requested scope.

This can replace the Mustache page's `render/1` while retaining its layout:

```erlang
render(#{data := #{title := Title, name := Name}}) ->
    zev_html:render(zev_html:element(section, [
        zev_html:element(h1, Title),
        zev_html:element(p, Name)
    ])).
```

`element/3` accepts an attribute map. Binary children are escaped text.
Convert character lists with `zev_html:text/1`. Look up `zev_html:classes/1` and
`attrs/1` for conditional classes and ARIA values.

Include `-include_lib("zev_html/include/zev_html.hrl").` for element macros
and compiler diagnostics. Pass one child directly or return a list for
siblings, as in `?Section([?H1(Title), ?P(Name)])`. Helpers and branches can
return nested lists. Use `[]` to omit a child. Render the tree once and
return the resulting iodata from the page. Use `zev_view:view/2` to override
the layout or assets.

In OTP 28 views, use `<:-` when destructuring required row fields. Use
`<-` to skip mismatches intentionally. A filter alone, as in
`[?P(~"Empty") || Rows =:= []]`, emits zero or one child. Pair equal-length
lists with `&&` and return a nested list for siblings in each iteration.
See “Conditions and loops” in `docs/site/priv/views/docs/html.md`.

## Cross a rendered-content boundary explicitly

Layout `content`/`head` and `zev_view:fragment/4` results are tagged HTML.
Convert trusted slots with `zev_html:raw(zev_view:content(Content))`.

`raw/1` validates UTF-8, without sanitization. Keep request/database text as
escaped children; validate URLs and avoid untrusted script interpolation.

Document layouts explicitly author `html`/`head`/`body`; `document/1` or
`?Document` adds the doctype. Include each slot once; pages under layouts supply
no document wrapper. Either renderer can use the other's layout. Check escaping
and exactly one document in the rendered response.

## Compose libraries without the bundle

Use only required packages and OTP applications; declare OTP 28. Keep setup
explicit and follow the application's supervision tree.

For example, with `fieldnotes_members_show_page` from the page recipe on the
code path, this creates a fixed, socket-free pipeline:

```erlang
Directory = "priv/views",
Loaded = zev_mustache:load(Directory,
    [~"members/show", ~"layouts/site"]),
View = zev_view:middleware(#{
    engine => mustache,
    engines => #{mustache => {zev_mustache, Loaded}},
    layout => ~"layouts/site"
}),
Routes = [{get, ~"/members/:id", zev_view:page(fieldnotes_members_show_page)}],
App = zev_web:compile(Routes, [View]),
Response = zev_web:handle(App, zev_web:request(get, ~"/members/ada")).
```

Allowlist every template/layout/partial; load during setup and reload explicitly.
`zev_web` dispatches, `zev_router` matches/builds paths, `zev_http` handles HTTP
values, `zev_view` composes pages/layouts, and `zev_mustache` loads/renders
templates. `zev_html` needs none of them. This pipeline opens no listener;
add supervised transport only for a network server.
