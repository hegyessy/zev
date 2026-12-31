Install the `zev` command and the tools it needs to create and run your first app.

## Install with Homebrew {#tools}

On macOS, install [Homebrew](https://brew.sh/) first. Check that `git --version` prints a version.

Run these commands outside any existing Ze'ev app. The first command adds Ze'ev's installation source to Homebrew once.

<div class="code-block terminal"><div class="code-label">Terminal</div><pre tabindex="0"><code>brew tap hegyessy/tap
brew install hegyessy/tap/zev
zev --version</code></pre></div>

Homebrew installs Ze'ev, Erlang, and rebar3. The last command prints the installed version that `zev new` uses. Inside an app, `zev --version` shows the project's version first.

These guides describe the current release of Ze'ev. Use Erlang/OTP 28 or newer for every standalone package, generated app, and framework checkout. Earlier behavior is recorded in [release history](/docs/release-history).

<details class="explainer"><summary>What do these tools do?</summary><p><code>zev</code> creates and runs projects. Erlang runs your code. rebar3 downloads libraries, builds your app, and runs tests.</p></details>

Run `zev doctor` to check the command-line tool (CLI), Erlang and rebar3. If a check fails, see [what doctor checks](/docs/cli#doctor). Inside an app, it also checks the project's tools. A new app may report a missing local CLI until you run your first project command.

To update the installed command, run `brew update` and then `brew upgrade hegyessy/tap/zev`. [Upgrade an existing app](/docs/versioning#development) separately.

Next, [create your first app](/docs/getting-started).
