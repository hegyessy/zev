# Add a page and test its rendered response

For fixed content such as About, use `bin/zev generate page about --template-only`
with CLI 0.7.0 or newer. It creates the template, GET route and response test
without an application page module. The route uses the existing
`zev_view:page(~"about", #{data => #{title => ~"about"}})` API and configured layout.
Keep the CLI and framework dependencies on the same release tag. `--no-route` tests
an isolated route with the app's view/asset configuration, not app registration
or protection. `--template-only` and `--script` cannot be combined.
When behavior becomes request-dependent, add an ordinary module that renders
the same template and replace the handler; retain the URL and layout instead of regenerating
over owned files. The [Pages guide](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/views.md)
shows the complete transition.

From the app root, run `bin/zev generate page members/show --path /members/:id`.
Substitute your app name for `fieldnotes`. Preserve existing routes/config.
Generators support `--dry-run`, refuse overwrites, and accept `--no-route`;
without `--path`, this page defaults to `/members/show`.

In `src/fieldnotes.erl`, include this entry in the list returned by `routes/0`:

```erlang
{get, ~"/members/:id", zev_view:page(fieldnotes_members_show_page)}
```

In `src/fieldnotes_members_show_page.erl`:

```erlang
-module(fieldnotes_members_show_page).
-behaviour(zev_page).
-export([get/1, render/1]).

get(#{params := Params}) ->
    case maps:get(~"id", Params) of
        ~"ada" -> {render, #{title => ~"Member", name => ~"Ada & friends"}};
        _ -> zev_http:text(404, ~"Member not found")
    end.

render(Ctx) ->
    zev_view:template(Ctx, ~"members/show").
```

In `priv/views/members/show.mustache`:

```html
<h1>{{data.title}}</h1>
<p>{{data.name}}</p>
```

`{render, Data}` sets `Ctx.data`, retaining middleware `Ctx.state`.
`{render, Data, #{status => 422}}` sets the response status; direct HTTP responses
skip rendering/layouts. Export and register each method. Browser writes need
the [form pipeline](forms.md).

With a supporting pinned revision, `zev_view:page(Module, Action)` selects an
exported one-argument action and validates it with `render/1` when declared.
Generated resource pages export `routes/0` and use `index/new/show/edit/create/update`
and optional `delete`, avoiding path dispatch. Keep method pages for ordinary page generation.
`zev_web:group(Middleware, Routes)` prepends shared checks before route-local
checks and returns flat declarations; nested groups retain outer-first order.
The generator can append resource routes inside one inspectable group already
supplying browser and store middleware; ambiguous or custom routes require
`--no-route`. It extends the literal list of models returned by `APP_db:models/0`.
Use `--manual-database` for a custom database. Review changes with
`bin/zev db status --offline` before applying `bin/zev db setup --offline`.
Create and edit share `priv/views/NAME/fields.mustache`. Bind permitted
inputs with `zev_model_form:bind/3`. Check the submitted revision against
the current row before binding. A model needs only `zev_store`.
A generated resource adds `zev_sqlite` and supervises its pool.

On a supporting CLI revision, resources generate `APP_NAME_paths`: its literal
`collection/0` owns the address; `pattern(index|new|show|edit|delete)` supplies
route declarations, and `index/0`, `new/0`, `show/1`, `edit/1`, `delete/1` supply
encoded URLs for page data, forms, and redirects. Change `collection/0` once to
move the resource. Pass positive integer IDs to the helpers.
Read `docs/generated/NAME.md` for the generated app’s rename steps. Helper calls
construct addresses without checking whether an endpoint was registered.
The source editor recognizes literal paths and the exact generated helper shape;
custom computed helpers or route lists require `--no-route`. It evaluates no
application source to discover addresses; preserve browser and ownership checks.

Ordinary handlers can return
`zev_http:json/1`, `redirect/1`, or `text/1` responses.

## Shared layout and components

Generated `config/0` selects `#{views => #{layout => ~"layouts/site"}}`;
framework defaults have no layout. The template `priv/views/layouts/site.mustache`
owns the document, stylesheets, `{{{head}}}`, and `{{{content}}}`. Include each
slot once; page templates supply the body. No layout module is generated.

Override with `zev_view:template(Ctx, Name, #{layout => OtherLayout})`.
Use a binary template name or a module exporting `render/1` for `OtherLayout`.
`#{layout => false}` disables it. Existing module layouts remain supported;
keep a module when it computes layout assigns or rendering. Layouts cannot nest.
Keep `head` for page scripts/styles. Registered assets use `zev_assets:url(Ctx, ~"site.css")` or
Mustache `{{#asset}}site.css{{/asset}}`.

Partials (`{{> components/member_card}}`) resolve from `priv/views/` and inherit
section/surrounding scopes. `{{#data.members}}` iterates; `{{^data.members}}`
handles emptiness. For explicit `data`, use
`zev_view:fragment(Ctx, ~"components/member_card", Inputs, #{})`.

Mustache escapes ordinary values even in triple braces. Only tagged rendered
content (layout slots/fragments) becomes HTML; never tag untrusted text.
Validate URL schemes separately and avoid untrusted script interpolation.

## Test through routing and layout

In `test/fieldnotes_members_show_page_tests.erl`:

```erlang
-module(fieldnotes_members_show_page_tests).
-include_lib("eunit/include/eunit.hrl").

member_test() ->
    App = zev:compile(fieldnotes, #{port => 0, sessions => false}),
    Response = zev_web:handle(App, zev_web:request(get, ~"/members/ada")),
    ?assertMatch(#{status := 200}, Response),
    Body = iolist_to_binary(maps:get(body, Response)),
    ?assertNotEqual(nomatch, binary:match(Body, ~"<h1>Member</h1>")),
    ?assertNotEqual(nomatch, binary:match(Body, ~"Ada &amp; friends")),
    ?assertEqual(1, length(binary:matches(Body, ~"<!doctype html>"))),
    ?assertMatch(#{status := 404},
        zev_web:handle(App, zev_web:request(get, ~"/members/unknown"))).
```

Run `bin/zev test`: expect 200, escaped text, one document, and 404 for unknown
members. Adapt the document assertion for fragment responses. Query tests pass
`#{query_string => ~"q=ada"}` to `zev_web:request/3`, separately from the path.
Build captured links with `zev_router:path(~"/members/:id", #{~"id" => Id})`.
