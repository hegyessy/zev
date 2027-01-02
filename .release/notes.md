# Ze'ev 0.16.0

Build [Folio](https://hegyessy.github.io/zev-docs/docs/folio-first/), a collaborative Markdown notebook, in fourteen chapters. Start with a single note and add search, autosave, Live previews, shared editing, attachments and recovery. The final chapters rehearse a PostgreSQL restore and deploy an OTP release on Render.

The release checks build the tutorial from the displayed files and exercise two writers, loss of access and recovery. Existing Ze’ev apps need no code or database changes. The downloadable Folio checkpoints retain their original 0.15 dependencies.

## Upgrade

From the app directory, run `bin/zev upgrade 0.16.0 --dry-run`, then `bin/zev upgrade 0.16.0`. The command updates every direct Ze’ev package, refreshes the lockfile and runs the app's tests. Review and commit `rebar.config`, `rebar.config.script` when present, and `rebar.lock`. Updating Homebrew only upgrades the global CLI.

Apply any configuration or data steps described above, then restart development servers and rebuild packaged releases. See the [upgrade guide](https://github.com/hegyessy/zev/blob/v0.16.0/README.md#upgrade-an-app).
