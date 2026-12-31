Give Fieldnotes shared styles and add one page with its own browser module. Continue in the same `fieldnotes/` app after [Remember a visitor](/docs/fieldnotes-sessions), with the server stopped.

## Style the shared site {#shared}

Replace the contents of `priv/static/site.css` with the shared styles below.

@snippet fieldnotes_assets "priv/static/site.css"

The generated layout already links this stylesheet through the `asset` helper. The helper generates `/static/site.css` from your asset configuration.

Append the notebook image, message and button to `priv/views/home.mustache`.

@snippet assets_markup "priv/views/home.mustache · append"

Append the card styles to the end of `priv/static/site.css`.

@snippet assets_css "priv/static/site.css · append"

Create the script in `priv/static/`. Make an `images/` folder there for the notebook file.

@snippet assets_js "priv/static/site.js"

@snippet assets_svg "priv/static/images/notebook.svg"

Add the script tag once before `</head>` in `priv/views/layouts/site.mustache`. Keep the existing stylesheet and `{{{head}}}` slot.

@snippet assets_script_tag "priv/views/layouts/site.mustache · inside head"

This small shared script checks for its controls before using them, so other pages can load it safely.

## Give one page its own behavior {#page}

Generate an interactive page from `fieldnotes/`.

@snippet page_behavior_generate "Terminal · fieldnotes/" terminal

Generation adds a page, template, test, route and starter script. Replace the generated page, template and `show.js`. Create `greeting.js` and `show.css` beside `show.js`. Keep the generated test.

@snippet page_behavior_page "src/fieldnotes_interactive_show_page.erl"

@snippet page_behavior_template "priv/views/interactive/show.mustache"

@snippet page_behavior_script "priv/static/pages/interactive/show.js"

@snippet page_behavior_helper "priv/static/pages/interactive/greeting.js"

@snippet page_behavior_style "priv/static/pages/interactive/show.css"

The page names its own script and stylesheet through render options. The layout's head slot receives their tags only on this page. The browser module imports its neighboring helper directly, with no bundler. Erlang passes the name in an escaped data attribute. JavaScript displays it with `textContent`.

## Check the browser result {#check}

Run `bin/zev test`, then `bin/zev server --port 4000`. At [home](http://127.0.0.1:4000/), expect the green notebook. Press **Say hello** to see “Hello from your browser!” Visit [the interactive page](http://127.0.0.1:4000/interactive/Ada) and press **Try the page script**. Expect “Ready, Ada.” in green.

Visit [the gardeners page](http://127.0.0.1:4000/teams/gardeners) at a wide and narrow browser width. The shared navigation should wrap, the cards should fit, and controls should retain visible keyboard focus. Check that the member and book lists still show your saved records. The preferences input starts empty again after the restart. The home page loads the shared `site.js`, but neither `pages/interactive/show.js` nor its page stylesheet.

Stop with `q().` and continue with [Package Fieldnotes](/docs/fieldnotes-release). [Static assets](/docs/static-assets) explains addresses and caching. [Page behavior](/docs/page-behavior) explains per-page tags. [Tailwind CSS](/docs/tailwind) and [fingerprinted assets](/docs/asset-manifests) are separate optional build workflows.
