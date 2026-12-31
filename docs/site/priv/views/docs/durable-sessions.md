Keep a browser signed in or remembered across an ordinary restart. The optional `zev_session_mnesia` store persists sessions on one Erlang node. Routes and session helpers stay the same as with the memory store from [Sessions](/docs/sessions).

## Keep a preference {#scenario}

Save a name, restart the server and refresh in the same browser. You should see the name again. Choose **Forget me** and restart once more. The name stays forgotten. The browser needs its original cookie throughout this exercise.

## Try the focused demo {#try}

Choose either this demo or the standalone app below. For the demo, run these commands from the Ze'ev repository root with OTP 28 or newer and rebar3. Use a new folder for the demo.

@snippet durable_sessions_try "Terminal · framework root"

Open `http://127.0.0.1:4002/`. Save, stop with `q().`, and repeat the serve command. After Forget me and another restart, expect “Nothing remembered yet.” Keep the same hostname.

## Install in another application {#install}

For a standalone copy, create `src/` and `config/` in an empty folder and copy the files below. In `rebar.config`, also copy the `{hex, ...}` entry from the `rebar.config` of an app made with `zev new`. It holds the package registry's address and public key.

<details class="explainer"><summary>Complete durable preference application</summary>
<div class="code-block"><div class="code-label">rebar.config</div><pre tabindex="0"><code>{{data.snippets.durable_sessions_dependencies}}</code></pre></div>
<div class="code-block"><div class="code-label">src/durable_preferences.app.src</div><pre tabindex="0"><code>{{data.snippets.durable_sessions_manifest}}</code></pre></div>
<div class="code-block"><div class="code-label">config/sys.config</div><pre tabindex="0"><code>{{data.snippets.durable_sessions_sys_config}}</code></pre></div>
<div class="code-block"><div class="code-label">src/durable_preferences.erl</div><pre tabindex="0"><code>{{data.snippets.durable_sessions_app}}</code></pre></div>
<div class="code-block"><div class="code-label">src/durable_preferences_page.erl</div><pre tabindex="0"><code>{{data.snippets.durable_sessions_page}}</code></pre></div>
</details>

From the new folder, run `rebar3 compile`. Use the first command below to open a setup shell. At the Erlang prompt, run the install expression and expect `ok`. Exit with `q().` and run the last command in your terminal.

@snippet durable_sessions_install "Terminal and Erlang setup prompt · follow labels"

Open `http://127.0.0.1:4002/` and save a name. Exit with `q().` and repeat only the last command from the same folder. Refresh the page to see the saved name.

In an existing app, [add the library](/docs/libraries#install), select `{zev_session_mnesia, YourTable}` and supervise the store through `children/0`. Install the table offline before first startup. Keep the same Erlang node name and load the same persistent [Mnesia](/docs/glossary#mnesia) directory at setup and startup. For a packaged app, follow [Private todos](/docs/private-todos#durable).

## Persistence and failures {#behavior}

By default a session expires after 30 minutes idle or eight hours total, including downtime. A missing table or a clock behind the last saved time prevents startup. Check the directory, node name and clock before trying again. On a storage timeout the app returns 503. Check the saved state before retrying a write.

Restoring an old backup can bring back sessions that people signed out of later. Use a fresh session table or namespace after a restore and require a new sign-in. See the [operator design record](https://github.com/hegyessy/zev/blob/main/docs/design/durable-sessions.md) for clock and durability limits.

