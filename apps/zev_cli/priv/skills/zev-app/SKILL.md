---
name: zev-app
description: Build and modify Erlang applications using Ze'ev or its independent libraries. Use for JSON APIs, real-time channels, routes, pages, forms, HTML components, live components, and application tests.
---

# Build with Ze'ev

Work from the app root (`rebar.config`, usually `.zev`). Follow project
instructions and existing conventions. This skill adds no release or deployment
workflow.

## Check the installed version

- Prefer project `bin/zev`; `bin/zev help` lists its commands. Read dependency pins
  in `rebar.config`, optional `rebar.config.script`, and `rebar.lock`; OTP
  applications live in `src/*.app.src`. Evaluate only trusted config scripts.
- `.zev-skill-manifest` beside this file identifies the skill's CLI bundle.
  CLI/skill versions can differ from runtime dependencies. Check the installed
  API; do not upgrade dependencies merely to fit an example.
- Ze'ev requires OTP 28+. Validate on OTP 28; new standalone packages declare
  `{minimum_otp_vsn, "28"}.`. Add only required libraries and their OTP applications.

## Read what the task needs

Choose the relevant reference; load another only when the task crosses its boundary.

| Task | Reference |
| --- | --- |
| API signature, options, errors, or version mismatch | [API lookup](references/api-help.md) |
| Route, page, Mustache, layout, or rendering test | [Pages](references/pages.md) |
| Browser form, session, CSRF, or record access | [Forms](references/forms.md) |
| Erlang HTML, mixed renderers, or standalone libraries | [HTML and libraries](references/html-and-libraries.md) |
| JSON handlers, bearer authentication, WebSockets or recovery | [APIs and channels](references/api-channels.md) |
| Server-rendered interactive components | [Live components](references/live-components.md) |

Generated apps: `src/APP.erl` owns routes/config; `src/APP_*_page.erl` page data;
`priv/views/` templates; `priv/views/layouts/` documents; `priv/static/` public
assets; `test/` EUnit. Keep secrets outside public assets/source. `.env` is not
loaded automatically.

Use ordinary functions and OTP supervision. Never derive atoms, module names,
or template filenames from request input. Prefer UTF-8 binaries (`~"text"`);
character lists and byte iodata are distinct.

## Verify and stop

Run `bin/zev test`/`build`, or `rebar3 eunit`/`compile` for independent consumers.
`zev:compile/2` supports tests without sockets but starts no workers or stores.
Test visible output and relevant failure cases.

Browser check: `bin/zev server --port 4000`; exit with `q().`. Automation:
`bin/zev server --no-shell --port 0`; use its printed address, stop with
Ctrl-C/SIGTERM. Track and stop owned servers. Restart after dependency or
`.app.src` changes. Report checks and remaining limitations.
