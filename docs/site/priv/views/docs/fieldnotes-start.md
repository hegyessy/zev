Build **Fieldnotes**, a small site for neighborhood gardeners. Across eight chapters you will add a directory, a live greeting, forms, saved members and books, browser preferences, styles, and a runnable release. Keep the same `fieldnotes/` folder throughout.

## Install the matching CLI {#source}

Use the current Ze'ev release throughout this tutorial. For a shorter introduction, use the [first-app quickstart](/docs/getting-started).

Follow [Installation](/docs/installation) to set up Ze'ev and Git. From your projects folder, check that `zev --version` shows the current release and `zev doctor` finds Erlang/OTP 28 or newer and rebar3. These chapters are verified on OTP 28.

If you built the quickstart, choose a different parent folder. Both examples create a directory named `fieldnotes/`. Start in a fresh terminal so earlier `APP_ORIGIN` or `ZEV_DATABASE` settings don't redirect browser checks or database commands.

@snippet fieldnotes_bootstrap "Terminal · your projects folder" terminal

This creates `fieldnotes/` and enters the app. Keep the generated `rebar.config`. It selects the framework libraries and project CLI that match your installed release. Later setup commands preserve those versions.

## Create a greeting page {#page}

Run the remaining commands from `fieldnotes/`. Use `bin/zev` to run the project's CLI directly.

@snippet fieldnotes_hello_generate "Terminal · fieldnotes/" terminal

The first local command downloads and builds the pinned CLI. Generation adds a page module, template, test and `/hello/:name` route. Replace the three files shown below. Keep the new route in `src/fieldnotes.erl`.

@snippet hello_page "src/fieldnotes_hello_page.erl"

@snippet hello_template "priv/views/hello.mustache"

@snippet test "test/fieldnotes_hello_page_tests.erl"

In `/hello/Ada`, the route captures `Ada` as `name`. `get/1` prepares that value, and `render/1` selects the template. Mustache replaces `{{data.name}}` with escaped text.

<details class="explainer"><summary>Reading the Erlang</summary><p>A module is a file of related functions. <code>get/1</code> means a function named <code>get</code> taking one argument. Maps store named values, and a clause can match the values it needs. Expressions and function definitions end with a full stop. See <a href="/docs/erlang-basics">Just enough Erlang</a> when you want the punctuation explained.</p></details>

## Check the first checkpoint {#check}

Run `bin/zev test`. Expect all tests to pass. Then run `bin/zev server --port 4000` and open [http://127.0.0.1:4000/hello/Ada](http://127.0.0.1:4000/hello/Ada). Expect **Hello, Ada.** The generated home page at `/` still works.

Change the greeting in `priv/views/hello.mustache` and save. The browser refreshes. Restore the displayed template before continuing so later checkpoints match.

The server terminal now has an Erlang prompt such as `1>`. Type `q().` and press Enter to stop it and return to your normal terminal. Stop this way before each later chapter's generation or database commands.

@snippet tree "The fieldnotes/ project"

Keep source files and `rebar.lock` in Git. The lockfile records the exact dependency versions. The `_build/` folder contains replaceable build output.

Continue with [Pages and shared HTML](/docs/fieldnotes-pages). For the ideas behind this chapter, see [Routing](/docs/routing) and [Views](/docs/views).
