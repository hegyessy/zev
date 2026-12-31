# Ze'ev 0.11.0

- **Moving an app takes one command.** Ze'ev packages now install by version
  from a signed package registry, as in `{zev_live, "~> 0.11.0"}`. New apps
  use it already. In an existing app, update the installed CLI, commit your
  work, preview with `zev registry --dry-run`, then run `zev registry`. It
  updates the dependencies, launcher and lockfile together and runs your tests.
  A failed download restores the original files. `zev upgrade` in an app that
  still uses Git releases cannot install this release.

- Live keeps drafts and file selections on the correct form even when a
  field is named `id`. Large forms and lists take less work to update.
  Controllers still receive the complete `zev:updating` fragment. Its
  owner document now changes on each update.

- Update large ordered lists with [Live rows](https://github.com/hegyessy/zev/blob/main/docs/site/priv/views/docs/live-components.md#rows)
  or reuse rendered rows in an ordinary Erlang process with `zev_live_rows`.
  The matching browser client can copy unchanged spans. Older clients keep
  receiving ordinary edits. Live also reduces the cost of ordinary Unicode
  edits and keeps a focused field attached during eligible same-list moves
  in browsers without `moveBefore()`.

- Group reader notifications behind queued writes with `zev_batch:new(mailbox)`,
  or set `window => mailbox` on a channel membership. Each command keeps
  its reply. Existing timers and immediate delivery are unchanged.

- Diagnose slow updates with [`zev_metrics`](https://github.com/hegyessy/zev/blob/main/examples/metrics/README.md).
  In an ordinary OTP app or a Live board, compare reads, rendering, pending
  notifications, server writes and channel acknowledgements. Observation
  is off by default and adds no dependency, server or network endpoint.

- Share board changes between servers with `zev_relay`, track connected
  users with `zev_tracker`, or [combine them](https://github.com/hegyessy/zev/blob/main/examples/peers/README.md).
  Each optional package uses only OTP 28 and starts no background services.
  Existing local subscriptions and the default bundle are unchanged.

- Use [channels](https://github.com/hegyessy/zev/blob/main/examples/channels/README.md) for authorized requests and
  current-state broadcasts in an OTP application. Add `zev_websocket` to
  [connect app and game clients](https://github.com/hegyessy/zev/blob/main/experiments/channels/README.md) over JSON.
  Live continues to use POST and SSE.
- **Lifecycle change.** `zev_channels` now owns the shared notifier, batching
  and presence modules. Starting `zev_web` through OTP starts that dependency.
  Existing calls and the `zev_web` subscriber limit still work. A configured
  `zev_channels` limit takes precedence. Stopping `zev_web` alone leaves
  the notifier running. Restart `zev_channels` to apply a new limit.

- Group refreshes with `zev_batch`, track connected processes with
  `zev_presence`, or change topics without reconnecting with
  `zev_events:replace/2`. The first two helpers use only Erlang timers,
  messages and monitors. See the [examples](https://github.com/hegyessy/zev/blob/main/experiments/commons/README.md#choosing-the-pieces).
  **Compatibility change.** Topic lists now distinguish exact terms as
  Erlang process groups do. For example, `1` and `1.0` consume two of
  the 16 topic slots. Check lists that previously relied on these merging.
- A concurrency replay covers all
  five apps and a shared Live test client for concurrent browser sessions.

- Live tabs can reconnect in bursts with less delay for other users' events.
  The registry indexes tabs and session counts. Connection limits and the
  browser protocol stay the same.
- The experimental shared Markdown editor accepts independent insertions,
  deletions and replacements by character ID. It streams smaller insertion
  updates and shows up to 12 recent cursors in view. The preview now needs
  JavaScript. Use the matching experiment server and browser script together.
- Try [Commons](https://github.com/hegyessy/zev/blob/main/experiments/commons/README.md), three local Zev Live
  experiments with a multiplayer map, a shared SQLite board and a service
  dashboard. It includes
  repeatable concurrency tests.

## Upgrade

This release moves Ze’ev packages from Git tags to a signed package registry. `zev upgrade` cannot make that move, so use `zev registry` once.

1. Update the installed command with `brew update` and `brew upgrade hegyessy/tap/zev`.
2. Stop the development server. From the app folder, commit your configuration and lockfile.
3. Run `zev registry 0.11.0 --dry-run` and review the plan. Use the installed `zev`, not the app's `bin/zev`, which is older than this command.
4. Run `zev registry 0.11.0`. It updates the dependencies, launchers and lockfile, then runs the app's tests.
5. Check the lifecycle and compatibility changes above, then review and commit the changed files. Restart the server and rebuild packaged releases.

If your app copies `zev-live.js` into an asset bundle, replace it with the version from this release.

The move replaces `bin/zev.escript` and `bin/tailwind`, so reapply any edits you made to them. A `rebar.config` that already has a `hex` entry for other repositories needs the registry added by hand; the command prints the entry. An existing `Dockerfile` keeps working and no longer needs GitHub access for Ze’ev packages.

See [Move an app to the package registry](https://hegyessy.github.io/zev-docs/docs/cli/#registry). Later releases use `bin/zev upgrade`.
