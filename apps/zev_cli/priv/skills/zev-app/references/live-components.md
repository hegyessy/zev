# Live components

Check the installed revision with [API help](api-help.md). Read
`zev_live:components/2`, `component/1,2`, `assets/0` and the callbacks you need.
Keep every framework package and the CLI on the same release tag. Updating
the CLI does not update application dependencies. Use OTP 28 or newer.

## Add one to an existing page

From the application directory preview `bin/zev g live greeting --dry-run`,
then run `bin/zev g live greeting`. This generates a component and test.
It sets up live, HTML, session and CSRF dependencies, including the
client in static assets. `bin/zev add live` applies the setup alone.
For a full commit pin, match `zev_mustache` and `zev_view` to that ref.
If setup prints `rebar3 upgrade zev_mustache,zev_view`, run it before building.

- Wrap the GET and any existing POST for that path in
  `zev_live:components(fieldnotes_greeting_live, Routes)`. Put
  `zev:browser()`, shared access checks and record lookup before component
  middleware. For a GET alone the helper supplies the POST. On a group
  with both methods you can add `zev_live:components(Module)` as middleware.
- Put `{{{live}}}` in the Mustache body or call `zev_live:component(Ctx)` for
  HTML iodata. Keep ordinary forms separate and their Save handlers intact.
  Include `<script src="{{#asset}}zev-live.js{{/asset}}" defer></script>`
  once per document. No page callback change is needed with Mustache.
- For a new URL, `--path /greeting` adds a two-line template and a GET using
  `zev_view:page/1`. Use this with Mustache discovery in `priv/views`. For
  a custom renderer or template list, omit `--path` and choose the view
  yourself. With `--no-route`, register the printed route manually.
  `--manual-setup` skips dependency, session and asset changes. Retain
  matching package pins, session origin and
  `static => #{include => [fun zev_live:assets/0]}`.
- For several components declare a map such as
  `#{~"date" => date_check, ~"tabs" => open_tabs}`. Place each ID once,
  using `{{{live.date}}}` or `zev_live:component(Ctx, ~"date")`. Give forms
  and controls unique IDs. Avoid nested component roots and forms.
- In a standalone `zev_web` app use session and CSRF middleware and serve
  `zev_live:client()` on a same-origin GET. No bundle or view dependency is
  required by the library.

Run `bin/zev test` and `bin/zev server`. Check the GET, one client script,
CSRF rejection, live interaction and the original layout and submissions.
See `docs/site/priv/views/docs/live-components.md` and its Hello example.

## Ownership

Each component has its own process, permissions, events and recovery. One
stream serves the document. Keep controls in one component when they must
update together. Keep permanent records in application storage.

| Callback | Responsibility |
| --- | --- |
| `mount/1` | Return `{ok, State}`. Subscribe only when `Ctx.live.connected` is true. Make mounts repeatable and clean up subscriptions. |
| `handle_event/3` | Optional. Check event names and untrusted fields. Return `{ok, NextState}`. |
| `handle_info/2` | Optional. Reread shared data on notifications to this component. |
| `outputs/1` | Optional. Return a map of current values with atom keys. Keep it pure. |
| `render/1` | Return escaped UTF-8 HTML iodata. Leave the layout and writes to other code. |

For a value local to one document, connect the receiver in the route with
`#{module => saved_copy, inputs => #{watch => {~"date", checking}}}`.
Handle `{input, watch, Value}` in `handle_info/2`. Inputs start at `none`,
clear when the source stops and can skip intermediate values. Authorize
receivers for what they show. See `zev_live:components/1` for limits.

Any declared ID is requestable. For a private component use
`#{module => Module, authorize => fun allowed/1}` as the value for its ID.
Read the session snapshot with `zev_session:get/3`, check current permissions
and recheck them atomically with writes. Change sessions in HTTP handlers.
Access loss clears the affected component. Session loss ends the connection.

## Editing and recovery

Use [ordinary forms](forms.md) for request-based feedback and saves. Inside
a live component, use stable unique form and control IDs, `data-zev-change`
for validation and `data-zev-submit` for submission. Validate binary values,
lists for repeated names and file maps (`filename`, `content_type`, `data`).
Unchecked and disabled controls are absent. Upload only on submission.
Choose storage paths independently of supplied filenames.

Check the installed API first. When supported, return `{replace, ~"/books"}`
after a successful submit to replace the detail page in browser history.
Choose a root-relative path in the application. Keep errors in component
state. Use `zev_test_live:with_component/4` with a signed-in test client to
exercise a form by ID through `change/3` and `submit/3`. Check Back in a browser.

A crash remounts the affected component. Reconnecting mounts all active
components from current data and revalidates eligible drafts. Saves never
replay. Passwords, hidden fields and files do not recover. A full reload
loses drafts. Reread stored data after an uncertain write. Keep scripts
outside updated HTML. Listen for `zev:updated` when needed.

For the working example, see `docs/site/priv/views/docs/live-member-editor.md`
and `docs/site/priv/docs/snippets/live_{install,manifest,app,editor,summary,layout,store}.txt`.
Coordinate connection limits, callback budgets, HTTP listener settings and
SSE subscriber capacity. Cross-node events require shared sessions, namespace,
code and records and a reachable owner on trusted BEAM nodes.
