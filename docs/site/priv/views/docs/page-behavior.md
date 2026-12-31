Give one page a button that greets the visitor by name. Only visits to that page load the JavaScript and stylesheet for the button.

## Add it {#add}

In `fieldnotes/` from [Your first app](/docs/getting-started), stop the server and generate a page with a script. The generated layout already includes the `{{{head}}}` slot once inside `<head>` for page-specific tags.

@snippet page_behavior_generate "Terminal · fieldnotes"

This creates the page module, its template and test, a GET route, and `priv/static/pages/interactive/show.js` with a working button.

## Use it {#use}

Replace the generated page module and template with the next two files. The page reads the name from the `:id` part of the address. When it renders, `zev_assets:url/2` looks up the public addresses of its script and stylesheet.

@snippet page_behavior_page "src/fieldnotes_interactive_show_page.erl"

The template passes the name to the browser through `data-name`. Mustache escapes the value inside the quotes, and JavaScript reads it back unchanged.

@snippet page_behavior_template "priv/views/interactive/show.mustache"

Replace `show.js` and create `greeting.js` and `show.css` beside it. The script is a native browser module, so it can import a neighboring file. Include the extension because the browser resolves `./greeting.js` relative to `show.js`.

@snippet page_behavior_script "priv/static/pages/interactive/show.js"

@snippet page_behavior_helper "priv/static/pages/interactive/greeting.js"

@snippet page_behavior_style "priv/static/pages/interactive/show.css"

Run `bin/zev test`, then `bin/zev server --port 4000`. Open [the interactive page](http://127.0.0.1:4000/interactive/Ada) and press **Try the page script**. Expect “Ready, Ada.” in green. The home page loads none of these three files. Display server values with `textContent` and keep them out of script source and `innerHTML`.

## Limits {#limits}

`scripts` and `styles` are lists of root-relative or HTTP(S) addresses, accepted by `zev_view:template/3`, `zev_view:view/2`, fixed-template `zev_view:page/2` and the options of a callback result. Renderer metadata supplies defaults, callback options replace them, and explicit template or view options win; an empty list switches an inherited list off. Styles come before scripts. An Erlang layout places the tags with `zev_view:content(maps:get(head, Ctx))`. Fragments register no assets, and `layout => false` returns only the body.

There is no bundler. A browser library used this way must ship as browser-compatible modules. In an app with [fingerprinted assets](/docs/asset-manifests), move the script into your builder's sources and resolve its alias instead; generation does not add an entry to the manifest.

## Go further {#next}

- [Fieldnotes: styles and page behavior](/docs/fieldnotes-assets) runs this page's script and stylesheet.
- [Static assets](/docs/static-assets) covers the files themselves, their addresses and caching.
- [Live components](/docs/live-components) let an Erlang process update part of the page.
- A script that needs more data can fetch JSON from an ordinary [route](/docs/routing#responses).
