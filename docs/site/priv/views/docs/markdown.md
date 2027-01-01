Publish a Markdown article at `/blog/welcome` using your site's layout. Ze'ev takes the browser title from the article's first top-level `#` heading. You can also place the same article inside a Mustache card.

## Add it {#add}

From your projects folder run `zev new garden`, then `cd garden`. Add `zev_markdown` to `deps` in `rebar.config` at the same version as the rest of Ze'ev. Add `zev_markdown` to the `applications` list in `src/garden.app.src`.

@snippet markdown_dependency "rebar.config · additional dependency entry"

In `src/garden.erl`, add `engines` to the existing `views` map in `config/0`. This registers a renderer, a module that turns files into HTML, under the name `markdown`. Keep the IP setting and existing layout. Mustache remains the default for templates and layouts.

@snippet markdown_config "src/garden.erl · merge into config/0"

## Use it {#use}

Create `priv/views/articles/` and write your first article there.

@snippet markdown_article "priv/views/articles/welcome.md"

In `src/garden.erl`, add `{get, ~"/blog/welcome", zev_view:page(garden_article_page)}` to the list in `routes/0`. Create this page module. Its `render/1` selects the renderer registered above.

@snippet markdown_page "src/garden_article_page.erl"

Run `bin/zev server --port 4000` and open [the article](http://127.0.0.1:4000/blog/welcome). Expect “Welcome to the garden” in the browser tab and a three-item list in the article. Markdown is static, so template tags such as `{{data.name}}` stay literal. The address after “See” stays plain by default. To make it a link, write `<https://garden.example/basil>` or `[growing tips](https://garden.example/basil)`.

To try the card, replace only `render/1` and create the card template below. The page renders the article as a fragment, then passes it to the card as `data.article`.

@snippet markdown_fragment "src/garden_article_page.erl · alternative render/1"

@snippet markdown_card "priv/views/components/article_card.mustache"

A fragment is already-rendered HTML, so `{{data.article}}` inserts it without escaping it again. Expect “Featured article” above the heading. A fragment supplies no title to the layout. To keep the same browser title, have `get/1` return `{render, #{title => ~"Welcome to the garden"}}`. Explicit page data also overrides the heading when rendering Markdown directly.

### Turn bare addresses into links

To link web addresses in prose automatically, set `linkify => true` in the renderer options. With the original article, the address after “See” becomes a link.

@snippet markdown_linkify "src/garden.erl · optional renderer setting"

Start the address at the beginning of the text, after whitespace or after an opening parenthesis. Use lowercase `http://` or `https://` and a dotted ASCII domain ending in at least two letters, such as `garden.example`. Bare email and `www.` addresses stay plain. Code spans, code blocks and existing links keep their meaning. With `trusted_html` enabled, documents containing raw HTML skip automatic linking to avoid nested links.

## Limits {#limits}

Use Markdown for developer-owned files. Visitor-written Markdown is unsupported. Embedded HTML is escaped by default. Enabling `trusted_html` lets HTML through without sanitizing it. Links may be relative, anchors, `http`, `https` or `mailto`. A percent sign in a link address that is not part of an escape such as `%20` stays a percent sign: `[Sale](/sale?label=50%off)` links to `/sale?label=50%25off`. Escapes must spell UTF-8 text, so write `/caf%C3%A9` or `/café`. An address such as `/caf%E9` stops loading with `invalid_markdown_url`, the file and the start of that address.

Headings receive generated IDs. Use `## Heading {#my-id}` to keep an anchor stable when its wording changes. Loading allows 1 MiB per file, 16 MiB in total and five seconds per file. Link-heavy pages can reach the time or memory limit before the size limit. Break up very long lines and split large pages.

For a single UTF-8 document, `zev_markdown:compile/2` applies the same 1 MiB and five-second limits. Custom front matter parsers run in the worker and must return at most 1 MiB of UTF-8 body text. Pass required state explicitly.

Loading a file does not create a route. Declare each page's address yourself, or use a [content collection](/docs/content-collections) to publish a folder. To use another rendering library, write an [adapter](/docs/adapters#write).

## Go further {#next}

- [Content collections](/docs/content-collections) publishes a folder of articles with metadata, photos and a listing.
- [Components](/docs/components) explains fragments and partials.
- In an Erlang shell, `h(zev_markdown).` shows the engine options.
