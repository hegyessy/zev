A layout gives every page a shared document head, navigation and footer. Each page renders its own content, and the layout wraps it once.

## Add it {#add}

In [Your first app](/docs/getting-started), open `src/fieldnotes.erl` and find `views` in `config/0`. The generated app already selects `priv/views/layouts/site.mustache`. In an existing app, merge this setting into your configuration.

@snippet layout_config "src/your_app.erl · merge into config/0"

Here is a minimal layout showing the two slots. Keep your generated `<head>` to retain the shared stylesheet.

@snippet layout_template "priv/views/layouts/site.mustache"

`{{{content}}}` is where the page goes. `{{{head}}}` is where a page's own scripts and styles are added. Keep each slot once. The layout sees the page's `data`, so `{{data.title}}` becomes the browser title, and it sees request `state`, which is a good place for a site name.

## Use it {#use}

To share a header and footer, create `priv/views/components/site_header.mustache` and `site_footer.mustache`, then replace the layout’s `<body>…</body>` with the following.

@snippet layout_body "priv/views/layouts/site.mustache · body"

@snippet site_header "priv/views/components/site_header.mustache"

This header expects [middleware](/docs/middleware) to assign a site name under `state.site.name`. For a fixed name, replace `{{state.site.name}}` with `Fieldnotes`. Put `<footer>Made by the gardeners.</footer>` in the footer file. Visit `/` and `/hello/Ada` to see the same navigation and footer. The second navigation link needs the [gardeners page](/docs/views#module).

A page can choose another layout. Create `priv/views/layouts/focused.mustache` with the same two slots, then select it when rendering:

@snippet layout_override "src/fieldnotes_team_page.erl · alternative render/1"

Use `layout => false` to return the page's HTML on its own. A layout may also be an Erlang module exporting `render/1`. Set `layout` to the module name as an atom, for example `fieldnotes_layout`. In `render/1`, use `zev_view:content(maps:get(content, Ctx))` to extract the rendered page and the same call with `head` for the page's scripts and styles.

## Limits {#limits}

A page uses at most one layout. Share smaller pieces as [components](/docs/components). A template layout uses `views.engine`, even when the page selects a different `engine` for its content. For example, a Markdown page can use the same Mustache layout as the rest of the site. A module layout calls its own `render/1` instead.

The document above includes the `head` slot but no shared stylesheet. Add your site's stylesheet link as shown in [Static assets](/docs/static-assets). If a title or site name is blank, check the page's `data.title` or the middleware that sets `state`.

## Go further {#next}

- [Fieldnotes: pages and shared HTML](/docs/fieldnotes-pages) gives the app a shared header and footer.
- [Page behavior](/docs/page-behavior) adds scripts and styles that belong to one page through the `head` slot.
- [Show useful error pages](/docs/development#error-pages) gives missing addresses the same layout.
- [HTML in Erlang](/docs/html#use) explains how to include rendered content in an HTML tree.
