A page answers a web address with a template inside your application's layout. Fixed values and path parameters need only a template and route. A page module can keep validation, request handling and rendering together as a page grows.

## Add it {#add}

Start in `fieldnotes/` from [Your first app](/docs/getting-started) with the server stopped. Generate a fixed About page.

@snippet fixed_page_generate "Terminal · fieldnotes"

`--template-only` creates `priv/views/about.mustache`, `test/fieldnotes_about_page_tests.erl` and a GET route, with no page module. Edit the paragraph in the template and run `bin/zev test`. The generated test checks for a successful response and the heading `<h1>about</h1>`. Run `bin/zev server --port 4000` and open [About](http://127.0.0.1:4000/about) to see your paragraph in the existing layout. Stop with `q().`.

In `src/fieldnotes.erl`, the generated entry in `routes/0` names the template and its fixed values.

@snippet fixed_page_route "src/fieldnotes.erl · route entry"

`--path` changes the address and `--dry-run` previews the files. With `--no-route`, register the printed entry yourself. The generated test checks an isolated route using your views and assets. Test your app’s route registration and access policy separately. `--script` needs the ordinary page-module form.

## Use it {#use}

[A small site](/docs/small-sites#another) shows how to serve a template with `zev:get(~"/about", ~"about")`. The generated template needs a title, so its equivalent route is `zev:get(~"/about", ~"about", #{title => ~"about"})`. The third argument can also be a function that builds a data map for each request.

`zev:get/3` with that map builds the same Erlang tuple as the generated route above. To give just this page its own layout, add `layout => ~"layouts/profile"` alongside `data` in the options for `zev_view:page/2`. Create the corresponding [layout template](/docs/layouts#use) at `priv/views/layouts/profile.mustache`.

For a complete response, both `zev:get(Path, fun about/1)` and `{get, Path, fun about/1}` call your local `about(Ctx)` function. It can serve [HTML written in Erlang](/docs/html), return a redirect, or send JSON. You can mix these styles in the same application.

### Return a form from a handler {#handlers}

You can display and save a name in your app module. For this separate example, follow [Forms](/docs/forms#add) to install the session libraries and use its `config/0` and [preferences template](/docs/forms#use). In `src/fieldnotes.erl`, replace that example's `routes/0` with these functions. To keep existing routes, join your route list to the result of `zev_web:group/2` with `++`.

@snippet preferences_handlers "src/fieldnotes.erl · routes and handlers"

`zev:post(~"/preferences", fun save_name/1)` builds the tuple `{post, ~"/preferences", fun save_name/1}`. The group puts both routes behind `zev:browser()`, so the template gets a CSRF token and `save_name/1` receives the checked form fields.

Run `bin/zev server --port 4000` and open [Preferences](http://127.0.0.1:4000/preferences). Submit just spaces to see the error beside the field with HTTP 422. Submit Ada to save the name in your session and return to the form. Both responses that show the form use the same layout.

`zev:render(Ctx, Name, Data)` makes `Data` available to the template and layout with status 200. Use `zev:render(Ctx, Name)` to keep the context's existing data, which defaults to an empty map.

### Use a page module {#module}

Back in the original app with the About route, omit `--template-only` to generate a page module.

@snippet team_generate "Terminal · fieldnotes"

This creates the module, its template, a test and a route. The `:slug` placeholder captures one part of the address. At `/teams/gardeners`, the page receives `gardeners` as a parameter. The generated route is `{get, ~"/teams/:slug", zev_view:page(fieldnotes_team_page)}`.

Replace the generated page and template with the next two files. In the page module, `get/1` runs when the address is requested and returns the information to show. `render/1` chooses how to show it.

@snippet team_page "src/fieldnotes_team_page.erl"

`get/1` reads the slug from `params`. For a known team it returns `{render, Data}`, where `Data` is a map of named values. For anything else it returns a plain 404 response, which skips the template entirely. `render/1` names the template, and the values in `Data` appear there as `data.team.name` and `data.team.members`.

@snippet team_basic_template "priv/views/team.mustache"

The generated test requests `/teams/example`, which now returns 404. Replace it with the [Fieldnotes team tests](/docs/fieldnotes-pages#page) in `test/fieldnotes_team_page_tests.erl` and run `bin/zev test`. Expect a passing test for Ada and Sam at `/teams/gardeners` and another for the 404 at `/teams/unknown`.

`{render, Data, #{status => 422}}` renders the same way with a different status, and the options map accepts headers too. Pages can answer other methods by exporting `post/1`, `put/1`, `patch/1` or `delete/1`, with a route declared for each.

When one module serves several related addresses, name the function in the route instead: `zev_view:page(my_members_page, index)` calls `index/1`. Export `render/1` as before. Action names come from your code, never from the request.

<details><summary>Make the existing About page request-dependent</summary>

Keep `priv/views/about.mustache`, its test, `/about` and your layout. Create `src/fieldnotes_about_page.erl` with:

@snippet fixed_page_dynamic "src/fieldnotes_about_page.erl"

In `routes/0`, replace only the About entry's handler with `zev_view:page(fieldnotes_about_page)`. Run `bin/zev test`; the existing default-response test still passes. Open `/about?title=Our%20team` to see the requested title. Do not rerun the generator over your existing files. Extend the test for the new behavior as you add it.

</details>

## Limits {#limits}

The map you return replaces `data` for the template. Middleware values stay under `state`, and your own `state` key becomes `data.state`. A page applies at most one layout. Fixed-template handlers return status 200. Use a response handler or a page module to choose status or headers. Ze'ev checks the module, its `render/1` and any action named in a route at startup. A missing method callback fails when requested. For JSON, text or redirects, see [Routing](/docs/routing#responses).

`zev_view:template/3` can select an `engine` for that template; otherwise it uses `views.engine`. This selects the renderer for the page's content. A template layout still uses the configured default renderer, as explained in [Layouts](/docs/layouts#limits).

## Go further {#next}

- [Fieldnotes: pages and shared HTML](/docs/fieldnotes-pages) builds this page inside a growing app.
- [Templates](/docs/templates) explains what a template can display and how values reach it.
- [Layouts](/docs/layouts) wraps every page in a shared document.
- [Routing](/docs/routing#route-helpers) shows when to use `zev:get` with a template, data or a handler. Pair it with [`zev:post`](/docs/routing#post) for forms.
- In an Erlang shell, `h(zev_page).` and `h(zev_view).` show the full contract.
