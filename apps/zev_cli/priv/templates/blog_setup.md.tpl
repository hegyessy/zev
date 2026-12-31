# Your journal

From this application's root, run:

```sh
bin/zev build
bin/zev test
bin/zev server --port 4000
```

Open `http://127.0.0.1:4000@@PATH@@`. The listing shows the feature story first,
then the welcome post. Your existing `/` page and site layout are preserved.
Exit the server with `q().`.

## Publish a post

Create `priv/content/@@NAME@@/my-next-post.md`:

```markdown
---
title: My next post
date: "2026-03-01"
description: A short introduction for the listing.
---
# My next post

Write your story here.
```

In development, save the file and refresh `@@PATH@@`. The new post appears first
and is available at `@@PATH@@/my-next-post/`. Production releases include the
content present when you build the release. Add `draft: true` to hide a post.
Dates must be quoted `YYYY-MM-DD` or RFC3339 timestamps with a timezone. The
listing sorts their normalized `published_at` values, while displaying the
original `date` text. It currently shows ten posts; edit the limit in
`src/@@PAGE@@.erl` as your journal grows.

## Give one post its own design

`priv/content/@@NAME@@/field-notes/index.md` selects `layout: feature`, which
maps to `priv/views/@@LAYOUT@@_feature.mustache`. Its `styles` list names the
adjacent `feature.css`. Put images beside that Markdown file and reference them
with ordinary Markdown, such as `![A view of the valley](valley.jpg)`.

Layouts are allowlisted in the collection configuration in `src/@@APP@@.erl`.
Add an alias there before selecting another layout in front matter. HTML in
Markdown is disabled. Stylesheets and layouts are application code: review them
as carefully as other source files.

## Change the public prefix

In `src/@@APP@@.erl`, change only this collection's `path`, for example from
`@@PATH@@/:entry` to `/stories/:entry`. The listing moves to `/stories`, and
post links, journal backlinks, and bundled asset URLs follow automatically.
Keep the final `:entry` capture. Update the request paths in
`test/@@PAGE@@_tests.erl` to match your new public prefix.

`zev add content --dry-run` previews optional dependency setup. Repeating
`zev add content` is safe. Blog generation refuses existing scaffold files so
that later runs cannot overwrite your writing or design.
