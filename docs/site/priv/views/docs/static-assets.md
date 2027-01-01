A static asset is a file the browser asks for as it is: a stylesheet, a script, an image, a font. Put it under `priv/static/` and Ze'ev serves it. There is nothing to register.

File extensions are matched without regard to case. For example, `PHOTO.JPG` is served as JPEG, `.htm` as HTML, and `.csv` as CSV. Use an external file server for large media and byte ranges.

## Add it {#add}

Start in `fieldnotes/` from [Your first app](/docs/getting-started) with the server stopped. The file `priv/static/site.css` is served at `/static/site.css`, and subfolders keep their names. Create `priv/static/images/` and save this notebook image there.

@snippet assets_svg "priv/static/images/notebook.svg"

Then add the card to a template. The `asset` helper turns the image's file name into its public address:

@snippet assets_markup "priv/views/home.mustache"

In your layout's `<head>`, keep or add one link to `site.css`, then load the script:

@snippet assets_stylesheet "priv/views/layouts/site.mustache · inside head"

@snippet assets_script_tag "priv/views/layouts/site.mustache · inside head"

A name that does not exist raises `{unknown_asset, Name}` while the page renders, so a typo fails in a page test rather than as a broken image. From Erlang, `zev_assets:url(Ctx, ~"images/notebook.svg")` returns the same address, for example inside JSON.

## Use it {#use}

Append the styles below to `priv/static/site.css` and create `priv/static/site.js`.

@snippet assets_css "priv/static/site.css"

@snippet assets_js "priv/static/site.js"

From `fieldnotes/`, run `bin/zev server --port 4000` and open [the home page](http://127.0.0.1:4000/). Look for the notebook card. Select **Say hello** and expect “Hello from your browser!” The script’s `defer` attribute lets the browser read the HTML before the script looks for the button.

To add a font, copy a WOFF2 file into `priv/static/fonts/` and declare it in the stylesheet.

@snippet assets_font_css "priv/static/site.css · optional font"

Some files must live at the root of the site. Put those in `priv/public/`: `priv/public/favicon.ico` appears at `/favicon.ico`, and `priv/public/.well-known/security.txt` at `/.well-known/security.txt`. A `robots.txt` that allows crawling looks like this:

@snippet root_robots "priv/public/robots.txt"

Root files keep their fixed addresses even when the `/static` prefix changes.

## Limits {#limits}

File names may use English letters, digits, dots, underscores, hyphens and `@`; anything else, such as a space, stops startup with an error that names the file. Use lowercase extensions so the server identifies the format. Hidden files and symlinks are skipped, except the top-level `.well-known/` folder.

Assets load into memory at startup, within a default `static.max_bytes` budget of 16 MiB. Each response has an ETag, an identifier derived from the file's bytes. If a browser sends that ETag back and it still matches, Ze'ev answers 304 without resending the file. Eligible text files also have a gzip-compressed version; set `static.compress` to `false` if your proxy handles compression.

Saving a file reloads it while running `zev server` in development. In production, rebuild and restart.

Mustache tags are not evaluated inside CSS or JavaScript, and URLs in CSS resolve relative to the stylesheet. Ze'ev does not convert TypeScript, Sass or images; use your own tool and build its output before packaging. A library can publish files of its own through `static.include`, which is how [live components](/docs/live-components#add) serve their browser client. Large media and partial downloads need another approach.

## Go further {#next}

- [Fieldnotes: styles and page behavior](/docs/fieldnotes-assets) adds browser files to the cumulative app.
- [Page behavior](/docs/page-behavior) loads a script and stylesheet only on the page that needs them.
- [Build CSS with esbuild](/docs/asset-build) combines source files into one stylesheet before packaging.
- [Fingerprinted assets](/docs/asset-manifests) gives each build immutable addresses.
- [Tailwind CSS](/docs/tailwind) is another optional integration.
- [Configuration](/docs/configuration#files) sets the prefix, the budget and the public folder.
