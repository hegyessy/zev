Use these steps to see edits in the browser, check your app with tests, and recover from errors. Run commands from your app folder, such as `fieldnotes/` from [Your first app](/docs/getting-started).

## The zev command {#cli}

<div class="table-wrap"><table><thead><tr><th>Command</th><th>Result</th></tr></thead><tbody>
<tr><td><code>zev new NAME</code></td><td>Creates an app folder. Run this from your projects folder.</td></tr>
<tr><td><code>zev server</code></td><td>Starts the app and reloads saved changes.</td></tr>
<tr><td><code>zev generate page NAME</code></td><td>Creates a page, <a href="/docs/glossary#template">template</a>, test, and <a href="/docs/glossary#route">route</a>.</td></tr>
<tr><td><code>zev routes</code></td><td>Lists the methods and paths your app answers.</td></tr>
<tr><td><code>zev test</code></td><td>Runs the app's tests.</td></tr>
</tbody></table></div>

See [Command line](/docs/cli) for all commands and options.

Add `--script` when generating a page to give it a browser module. Follow [Page behavior](/docs/page-behavior) for a working button and safe server values.

## Work with an assistant {#skills}

The standard starter installs the optional `zev-app` [skill](/docs/glossary#skill) in `.agents/skills/zev-app/` for [Codex](https://learn.chatgpt.com/docs/build-skills) and `.claude/skills/zev-app/` for [Claude Code](https://code.claude.com/docs/en/skills). Commit the guidance with your app.

Open a fresh assistant session in the app folder. Try “Use the zev-app skill to add a members page at /members/:id, edit its template, and test its response.” Review the changes and run `bin/zev test`.

For existing apps, choose **one pair** of commands below. Each pair previews and then applies a change. The first installs Codex guidance, the second updates installed guidance and the last removes Codex guidance.

@snippet cli_skills "Terminal · your app folder" terminal

`install` defaults to both assistants. `update` and `remove` target installed copies. See [Command line](/docs/cli) for options.

Guidance comes from the project's CLI. If managed files changed or went missing, back up your edits and restore those files from Git before retrying. Move a custom `zev-app` folder aside before installing. Extra files, `AGENTS.md` and `CLAUDE.md` stay in place.

## Save a file and see your changes {#run}

Run `zev server` and open the printed address. Leave the terminal running. Edit `priv/views/home.mustache` and save. The browser refreshes after a successful update.

If you have edited a form, the page shows **An update is ready**. Finish or copy your input before choosing **Reload page**. Reloading loses unsaved input. Pages returned by form submissions also wait for this button.

<details class="explainer"><summary>Control browser refresh</summary><p>Use <code>zev server --no-browser-reload</code> to update the server but refresh the browser yourself. Use <code>zev server --no-reload</code> to turn off both. Stop the server with <code>q().</code> and Enter, including the full stop.</p></details>

`zev server --no-shell` runs without a prompt and stops with Ctrl-C. Use it for editor tasks and scripts. See the [background-server example](/docs/cli#server).

## What happens when you edit a file? {#restart}

<div class="table-wrap"><table><thead><tr><th>You edit</th><th>Result</th></tr></thead><tbody>
<tr><td>Templates, CSS, or images</td><td>Resources update. In-memory data stays available.</td></tr>
<tr><td>Erlang code in <code>src/</code> or headers in <code>include/</code></td><td>Ze'ev compiles (builds) the code, then restarts the app on success. Memory-only data resets. Refresh open forms.</td></tr>
<tr><td>Build settings or <code>.app.src</code></td><td>Reload pauses. Stop and restart the server when prompted.</td></tr>
<tr><td><code>.zev</code> or a library the app uses</td><td>Restart the server yourself.</td></tr>
</tbody></table></div>

Records saved in a database survive ordinary restarts. Browser [sessions](/docs/glossary#session) held only in memory do not. See [Records](/docs/records) for saved data.

## If your change does not appear {#recover}

<ol>
<li>Check the server terminal. Fix reported code or template errors and save again to retry.</li>
<li>Look for the browser's <strong>Reload page</strong> button.</li>
<li>Confirm you edited the running app's file. Tests, other apps, and downloaded libraries are not watched.</li>
<li>If the terminal requests a restart, stop with <code>q().</code> and run <code>zev server</code> again.</li>
</ol>

Failed compilation or resource updates keep the last working version. A build that runs for more than three minutes is stopped and reported as timed out. If compilation succeeds but the app cannot start, pages may be unavailable. Fix the error and save to retry.

## Testing & troubleshooting {#testing}

### Check that your page works {#tests}

The test from [Your first app](/docs/getting-started#personalize) checks that `/hello/Ada` succeeds and says “Hello, Ada.”

@snippet test "test/fieldnotes_hello_page_tests.erl"

Stop the server or open another terminal in the app folder. Run `zev test` and expect all tests to pass. If you change the greeting, update the expected text too.

<details class="explainer"><summary>What runs this test?</summary><p>EUnit is Erlang's test library. It runs test functions such as <code>page_test/0</code> that end in <code>_test</code> and take no arguments. This one sends a request directly to the app without starting a server.</p></details>

For [forms](/docs/fieldnotes-forms#validation), `zev_test:with_app/3` supplies a test client and a fresh in-memory session store. The client carries cookies and submits the form's [CSRF token](/docs/glossary#csrf).

[Generated resource tests](/docs/fieldnotes-records#setup) use `zev_store:temporary/2` to open an in-memory SQLite database for a single function call. They check the resource's routes and forms in isolation. Test your app's route registration, layout and access rules separately, signing in as a visitor would.

### When something goes wrong {#troubleshooting}

<dl>
<dt><code>No .zev project found</code></dt><dd>Enter your app folder before running the command.</dd>
<dt><code>eaddrinuse</code></dt><dd>The port is busy. Stop the other server or use <code>zev server --port 4000</code>. Open the new printed address.</dd>
<dt>A compiler error</dt><dd>Check the reported file and line, including punctuation on the preceding line. See <a href="/docs/erlang-basics">Just enough Erlang</a>.</dd>
<dt>A server error (500)</dt><dd>Find <code>Ze'ev request failed</code> in the server terminal.</dd>
</dl>

@snippet diagnostic "Server terminal · example" terminal

In this example, the map passed to `render/1` lacks a required key. Use the file and line after `At` in **your** report to find the lookup. Check which function supplies the map and how it spells the key.

### Show useful error pages {#error-pages}

For a custom 404, add `error_handler => #{404 => ~"404"}` to the map in `config/0` and create `priv/views/404.mustache`. The template gets `data.status` and `data.reason` and keeps status 404. The same pattern works for 400, 405 and 500. A 500 also includes `data.error_id`. See [A small site](/docs/small-sites#routes).

To share one template across errors, try this alternative in the app from [Your first app](/docs/getting-started). Stop the server. In `fieldnotes/`, replace `src/fieldnotes.erl`, retaining any extra routes and settings. Keep the generated layout.

@snippet errors_app "src/fieldnotes.erl"

Create the page module and the `priv/views/errors/` folder with its template.

@snippet errors_page "src/fieldnotes_error_page.erl"

@snippet errors_template "priv/views/errors/request.mustache"

`show/1` selects a message and returns the original status. The page and layout receive a fresh context without the original request details, session or app state. Keep them usable when the database is down.

Run `zev server`. Open `/missing` for “Page not found” (404) and `/broken` for “Something went wrong” (500). The reference matches the `x-zev-error-id` header and server report. The deliberate `/api/missing` response stays JSON (404).

Stop with `q().`. Keep the demonstration routes while you create this test and run `zev test`. Expect passing tests even though requests to `/broken` deliberately trigger error reports.

@snippet errors_tests "test/fieldnotes_error_page_tests.erl"

The handler runs once outside middleware for routing errors and unexpected exceptions. Return a response without cookies, session changes or a stream. If rendering fails, Ze'ev keeps the plain response, status and error ID. Early parsing errors, timeouts and oversized requests bypass the handler.

Before deploying, remove the `/broken` route and the comma before it. In `error_pages_test/0`, remove the block starting at `{Failure, _}` and ending just before `{Json, _}`. In `failed_error_page_test/0`, remove the lines from `{Failure, _}` through the last assertion and drop the comma after the preceding assertion. Run `zev test` again.

### Ready to run outside development? {#release}

Follow [Package a release](/docs/releases) to build and try a runnable copy of your app.
