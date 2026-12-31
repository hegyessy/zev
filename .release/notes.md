# Ze'ev 0.11.1

- **Ze'ev is open source.** Every package carries the [BSD 3-Clause
  license](https://github.com/hegyessy/zev/blob/v0.11.1/LICENSE).

- **Packaged releases use a random control cookie.** Each user running a
  release gets one in `~/.erlang.cookie`, created before the first start and
  readable only by them. New apps are set up this way. In an existing app, stop
  the release, delete the `-setcookie` line from `config/vm.args`, then add
  `config/cookie.sh` and its `relx` entries from [Stable local
  identity](https://hegyessy.github.io/zev-docs/docs/releases/#stable-local-identity) and
  rebuild. If you use the generated `Dockerfile`, replace
  `--home-dir /app --no-create-home app` with `--create-home app` and add
  `HOME=/home/app` to its `ENV` line. Run control commands as the same user,
  who needs a writable home folder.

## Upgrade

From the app directory, run `bin/zev upgrade 0.11.1 --dry-run`, then `bin/zev upgrade 0.11.1`. The command updates every direct Ze’ev package, refreshes the lockfile and runs the app's tests. Review and commit `rebar.config`, `rebar.config.script` when present, and `rebar.lock`. Updating Homebrew only upgrades the global CLI.

Apply any configuration or data steps described above, then restart development servers and rebuild packaged releases. See the [upgrade guide](https://github.com/hegyessy/zev/blob/v0.11.1/README.md#upgrade-an-app).
