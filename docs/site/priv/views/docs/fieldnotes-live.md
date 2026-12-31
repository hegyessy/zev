Preview a visitor's name as they type, without leaving the page. Continue in the same `fieldnotes/` app after [Pages and shared HTML](/docs/fieldnotes-pages), with the server stopped.

## Add live support {#setup}

Run these commands one at a time in `fieldnotes/`. Each `--dry-run` previews the files the next command will change.

@snippet fieldnotes_live_generate "Terminal · fieldnotes/" terminal

Setup adds matching `zev_live`, HTML, session and [CSRF](/docs/glossary#csrf) packages at the version already in `rebar.config`. It keeps your existing layout and site middleware. Generation creates `src/fieldnotes_greeting_live.erl` and its test. The `--path /greeting` option also adds a GET route and a template. Find these additions in the generated files. Leave them in place.

@snippet live_greeting_routes "src/fieldnotes.erl · added to routes/0"

@snippet live_component_template "priv/views/greeting.mustache"

`zev_view:page/1` renders the template in your existing layout. Here the component fills the content slot. On another page, put the same two lines between other HTML elements. `zev_live:components/2` supplies the POST that carries events and updates at the same path.

`zev:browser()` loads a browser session and checks the origin and CSRF token on submissions. These checks protect browser writes. Anyone can use this greeting without signing in.

## Read the live module {#module}

Keep the module your CLI generated. It uses the component ID for the form and input IDs and passes the form’s children as a list.

@snippet live_greeting "src/fieldnotes_greeting_live.erl"

`mount/1` keeps the component ID and starts with an empty name. `handle_event/3` updates that value when the named event arrives. `render/1` builds escaped HTML from the current state. Keep the form and input IDs stable so updates preserve the visitor's typing and cursor.

<details class="explainer"><summary>HTML written in Erlang</summary><p>The included header supplies <code>?Form</code> and <code>?Input</code>. The list inside <code>?Form</code> puts the label, input and greeting in that order. On OTP 28, <code>~"text"</code> is a UTF-8 binary. The <code>case</code> expression returns one binary for a stranger or a list of binaries that includes the visitor’s name. <code>zev_html:render/1</code> escapes the text. See <a href="/docs/html">HTML in Erlang</a> for a page that lists team members.</p></details>

## Check typing and recovery {#check}

Run `bin/zev test`, then `bin/zev server --port 4000`. Open [the live greeting](http://127.0.0.1:4000/greeting). Expect the Fieldnotes header and “Hello, stranger.” Type `Ada`. The greeting becomes “Hello, Ada.” without navigating. Typing `<Ada>` must display those characters as text.

Reload the page. Expect an empty input and “Hello, stranger.” again. The name belongs to the connected component. An interrupted connection mounts it again and revalidates recoverable typing. Ze’ev never replays a save automatically.

The earlier home, hello and gardeners pages still work. Stop with `q().` and continue with [An ordinary form](/docs/fieldnotes-forms). [Live components](/docs/live-components) explains the callback contract and limits. The separate [live member editor](/docs/live-member-editor) later adds shared storage, validation and access checks.
