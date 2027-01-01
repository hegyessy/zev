A content collection publishes a folder of articles, their accompanying files and a listing. Use it for a journal whose ordinary posts and individually designed stories share one address space.

Keep every framework dependency, including `zev_cli`, `zev_dev` and optional packages, on the same version.

## Add it {#add}

With the [CLI installed](/docs/installation), run `zev new garden` in your projects folder, then `cd garden`. If you already have a `garden/` app, stop the server and run these commands from that folder.

@snippet blog_setup "Terminal · garden/" terminal

The previews show the complete file plan. Setup installs `zev_content`, `zev_markdown` and `zev_frontmatter`. You can repeat setup safely. Generation adds a listing page, two editable article layouts, example posts, tests and `docs/generated/posts_blog.md`. It preserves your home page, site layout and other collections. It refuses existing scaffold files or configuration it cannot safely inspect before writing changes.

Open [the journal](http://127.0.0.1:4000/journal). Expect “Field notes from a slower afternoon” first, followed by “Welcome to the journal”. Follow each link to compare the feature story's custom colors and layout with the ordinary post. Leave the server running for the next step.

The generated app module adds this collection to `config/0`:

@snippet content_config "src/garden.erl · content setting"

`directory` is relative to the application, beneath `priv/`, so the content travels with a release. `path` sets article addresses; its final placeholder receives each article's slug. `index` is an ordinary page module served at `/journal`. These are public routes. For protected content, compose explicit collection routes inside your own [route group](/docs/middleware#use).

## Use it {#use}

Create `priv/content/posts/my-next-post.md`. Front matter is the metadata between `---` markers; the rest is Markdown:

@snippet blog_post "priv/content/posts/my-next-post.md"

Save the file and refresh `/journal`. Expect “My next post” first. Its link opens `/journal/my-next-post/` without any route or Erlang edits. The last part of that address is the article's **slug**. Set `slug` in the front matter to override the file name. Set `draft: true` to hide the article and its assets.

Dates keep their original display text. The collection also provides `published_at`, a UTC timestamp in microseconds, so timestamps with different timezone offsets sort chronologically. Use quoted `YYYY-MM-DD` dates or RFC3339 timestamps with a timezone and up to six fractional digits. Missing dates sort after dated posts. The generated listing calls this small API, which returns flat article attributes and pagination metadata:

@snippet blog_list "src/garden_posts_blog_page.erl · listing query"

Each article includes its public `url` for direct use in templates. The generated listing shows up to ten posts. Change `limit` to show up to 100, or add `filter => #{title => ~"Welcome to the journal"}` to select just the welcome post by its exact title. The result's `meta.has_more` flag tells you whether more posts matched.

To look up one post in the same request, call `zev_content:find(Ctx, posts, ~"welcome")`. It returns `{ok, Article}` or `not_found` for a missing or draft post. Both calls read the collection already prepared for that request. They require no database.

For an individually designed post, keep Markdown and assets together in a folder. The generated `priv/content/posts/field-notes/index.md` selects `layout: feature` and `styles: [feature.css]`. Its collection's `layouts` map permits that layout name; an unknown name fails loading. Edit the corresponding Mustache layout and adjacent CSS. Put a photo beside `index.md` and add a Markdown image link with `valley.jpg` as its destination. Article URLs end in `/`, so that link resolves beside the article. The layout's `{{{head}}}` slot includes the stylesheet automatically.

To move the entire journal, stop the server with `q().`. Change `content.posts.path` in `src/garden.erl` to `~"/dispatches/:entry"`. After restart, the listing, articles, generated backlinks, styles and image addresses use `/dispatches`. Update the explicit request paths in `test/garden_posts_blog_page_tests.erl`. The old addresses have no automatic redirects.

## Limits {#limits}

The shorthand uses Markdown with raw HTML escaped. Layouts and stylesheets are developer-owned application code. Only adjacent PNG, JPEG, GIF, WebP, AVIF, ICO and CSS files are served, within a default 16 MiB asset budget. Hidden files, symlinks, deeper asset folders and other formats are excluded; a stylesheet referenced in metadata must exist beside its article.

Duplicate slugs, unknown layouts and malformed metadata fail preparation, including metadata on drafts. Front matter accepts text, numbers, `true`/`false`, lists and nested maps. YAML anchors (`&name`), aliases (`*name`), merge keys (`<<`) and tab indentation are unsupported: preparation fails with the file and line instead of publishing different values. Repeat the value where you need it, indent with spaces, and quote text that starts with `&` or `*`. Close front matter with a line that is exactly `---`. After a `...` line, or a `---` line with anything else on it, more text counts as a second YAML document and fails with that line. Front matter may be up to 24 KiB (24,576 bytes) per file. A larger block fails preparation with `frontmatter_size_limit` and the file; keep long text in the article body. Leap seconds and unknown timezone `-00:00` are unsupported. Existing `date` sorting remains text sorting; use `published_at` for chronological order.

Development reload replaces the collection atomically. A failed reload keeps the previous snapshot; an initial loading failure prevents startup. Packaged releases contain the content present at build time. Feeds, tag pages and text search are not generated.

### Protect a collection {#protected}

For an app with the sessions and `tasknotes_auth:require/2` check from [Sign in](/docs/auth), use explicit engine and route composition. From that app folder, install the optional libraries with `bin/zev add content`. Copy the Markdown example above to `priv/views/articles/my-next-post.md`. Merge this engine registration into the existing `views.engines` map and append the grouped route contribution to `routes/0`; keep the app's session settings and layout:

@snippet content_protected "src/tasknotes.erl · config/0 and routes/0 additions"

The engine's `prefix` selects the source folder beneath `priv/views`; keep its public `path` and route declaration matching. Restart and visit `/journal/my-next-post/`: a signed-out visitor is redirected to sign in, and an authenticated visitor sees the article. The group covers article redirects and assets as well as article pages. Place any listing route inside the same group. Do not also declare this collection under `content`, which would add public routes.

This lower-level composition also supports other [renderers](/docs/adapters#renderer). In an Erlang shell, `h(zev_content, load, 2).` and `h(zev_content, routes, 2).` describe the options.

## Go further {#next}

- [Static sites](/docs/static-export#collections) exports a selected collection, its listing and adjacent assets for hosting without Erlang.
- The generated `docs/generated/posts_blog.md` walks through writing and designing posts.
- [Markdown](/docs/markdown) explains rendering; [Layouts](/docs/layouts) explains presentation.
- In an Erlang shell, `h(zev_content).` describes reading a collection directly. Use `h(zev, config, 2).` for the shorthand.
