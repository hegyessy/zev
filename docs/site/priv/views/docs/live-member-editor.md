Build a member editor with two [live components](/docs/live-components).
One holds the draft in each browser. The other shows the latest saved name
and team to everyone. You’ll try a competing save and revoke access while
both browsers are connected.

Use OTP 28 or newer. Start with [Your first app](/docs/getting-started) if
you have yet to run a generated app. [HTML views](/docs/html) explains the HTML helpers.

## Create the application {#create}

In your projects folder, create a fresh application.

@snippet live_create "Terminal" terminal

The remaining paths are relative to `live_members/`. In `rebar.config`, add these
entries to the existing `deps` list. Use the same version for every Ze'ev
dependency, including `zev`, `zev_cli`, and `zev_dev`. Keep
`{minimum_otp_vsn, "28"}`.

@snippet live_install "rebar.config · additional dependencies"

`zev_live` brings its web, session, and CSRF dependencies. `zev_html` is separate.
A component can return any HTML iodata, the Erlang representation of nested
binaries and byte lists. This example uses `zev_html` to escape member values safely.
Replace `src/live_members.app.src` so the optional applications start too:

@snippet live_manifest "src/live_members.app.src"

## Add routes and demo profiles {#application}

Replace `src/live_members.erl` with the module below. It serves a profile
chooser at `/`, so remove the generated `test/live_members_home_page_tests.erl`
that still expects the starter welcome heading.

@snippet live_app "src/live_members.erl"

The ordinary GET for `/member` renders an editor and a saved summary.
`zev_live:components/2` adds the matching POST for the stream and events.
Both requests pass through `zev:browser()` and `require_member/2`. The
first loads the session and checks the origin and CSRF token on POST.
The second protects the whole route, including its ordinary HTML.

`static.include` supplies the installed library's public browser
bundle to the normal asset pipeline. It includes Ze'ev's DOM updater and needs
no copied JavaScript, CDN, or extra route declaration. The default URL is
`/static/zev-live.js`. The layout resolves its logical name with
`zev_assets:url/2`, so a changed static prefix is respected.

The bundle shares ordinary assets' byte budget, ETags, HEAD handling, configured
gzip, and resource reload. Its generated route appears in `bin/zev routes`.
Only the bundle returned by `zev_live:assets/0` is public. A conflicting logical
name or route prevents startup. If you disable static assets with `static => false`,
serve the script through a GET route using `zev_live:client/0` and use that
route's address directly in your layout.

Alice and Bob are **local demonstration profiles**. Anyone who can open
this application can choose either one without a password. In an
application with accounts, set `actor` only after verifying credentials, as in
[Sign in](/docs/auth), and use your record permission rules.

Each private component also declares `authorize`. It checks current
permission throughout the component’s lifetime. Hiding a component in the
template would still let the browser request its declared ID. The store
checks permission inside the save operation too.

Add the layout as `src/live_members_layout.erl`:

@snippet live_layout "src/live_members_layout.erl"

The handler calls `zev_live:component/2` once for each named component.
The layout takes already rendered HTML from the components or the sign-in
page. It uses `zev_html:raw(Body)` to place that trusted output after the
navigation. `?Document(Html)` adds the doctype. The layout loads one external
script under the application’s same-origin Content Security Policy.

The components share one browser stream. Each has its own Erlang process,
event sequence and access check. Only the editor handles browser events.
Only the saved summary subscribes to changes.

## Own the shared saved record {#store}

Create `src/live_members_store.erl`:

@snippet live_store "src/live_members_store.erl"

A `gen_server` is an Erlang process that handles calls one at a time. This one
owns the saved member, validates each save, checks the actor's permission, and
notifies subscribed summaries. It serializes calls from different browsers. **The
last successful server commit wins**, regardless of when either browser started
editing. There is no revision conflict to resolve.

The application supervisor starts this store. The store monitors each
summary process and removes its subscription when it stops. In a real
application, use persistent storage and publish notifications after a
successful commit.

This demonstration keeps records, permissions, and sessions **in memory**. A VM
restart loses them; a store crash resets its record and permission list. The
`reset/0`, `revoke/1`, and `stats/0` functions are local shell helpers for exploring
recovery and cleanup. They have no HTTP routes.

## Keep a draft in each editor {#editor}

Create `src/live_members_editor.erl`:

@snippet live_editor "src/live_members_editor.erl"

The editor loads the initial draft, validates changes, and saves explicit
submissions. Its state contains `draft`, `errors`, and `notice`, along with the
actor and CSRF token. These are ordinary application map keys.

Create the independent summary callback in `src/live_members_summary.erl`:

@snippet live_summary "src/live_members_summary.erl"

`mount/1` runs for the initial HTML and again in each connected component.
`Ctx.live.connected` distinguishes them. `Ctx.live.region` holds the binary
ID. Keep mounts safe to repeat. The connected summary subscribes before
reading the saved record. Its `handle_info/2` rereads current data after
a notification. For changing feeds, grouping notifications and tracking
departures, see [Share updates across tabs](/docs/live-components#shared).
The summary needs no `handle_event/3`. The editor needs no
`handle_info/2`.

`data-zev-change="validate"` sends current text fields when they change.
`data-zev-submit="save"` submits the current fields, including edits that have
not yet received a validation response. Both callbacks validate on the server.
The save callback does not assume that an earlier validation succeeded.

A save in another browser reaches only the summary. The editor keeps its
draft and receives no message. When state changes, the component renders
complete HTML. The stream omits unchanged components and sends either full
HTML or a smaller text patch. Patch offsets count Unicode code points,
including emoji. The client checks the previous stream version and remounts
just the affected component if a patch cannot be applied.

Stable form and control IDs let the client preserve draft values, focused
controls, text selection, and scroll position while applying updated HTML.

## Try two independent browsers {#try}

From `live_members/`, start the server:

@snippet live_run "Terminal" terminal

Open [http://127.0.0.1:4000/](http://127.0.0.1:4000/) and choose Alice. Open the
same address in a private window or a different browser and choose Bob. Ordinary
tabs share cookies; separate browser contexts give each profile its own session.
Both editors initially show **Morgan / Garden**.

1. Clear Alice's name. A field error appears without a full page reload. Enter
   **Alice's draft**, select some text in the field and leave it unsaved.
2. In Bob's editor, enter **Bob's saved name / Orchard** and save. Both summaries
   update. Alice's input still contains **Alice's draft** with the same selection.
3. Save Alice's form. Both summaries now show **Alice's draft / Garden**.
   Her save replaces Bob's name and team together.
4. In Alice's browser, choose **Leave the editor**. Both of her component
   processes end and the store removes her summary subscription. Choose
   **Return to the editor** to mount fresh components.

In the server's Erlang shell, run `live_members_store:stats().` once both
editors are connected. Expect two subscriber process IDs and `saves => 2`
after those two saves. To explore permission loss, run
`live_members_store:revoke(~"alice").` Alice's protected live content is cleared
when access is checked again. Bob retains access. Use
`live_members_store:reset().` to restore the demonstration's initial data and
permissions, then reload Alice's page. Stop the server with `q().`.

## Understand interruption and ownership {#recovery}

A component crash remounts only that component. If the replacement fails
to mount or crashes within five seconds of the first failure, that component
stays unavailable until reload. A lost stream remounts all active components.
The client recovers eligible form values and validates the draft again.
**It never replays a save.** Saved
data comes from the store. If the connection failed after the server committed
but before the browser received confirmation, the save result is uncertain.
Check the refreshed saved summary before deciding whether to save again. If a
save was queued but never sent, the client says so and asks you to save again
once connected. An oversized or malformed draft stays editable with a correction
notice; it does not trigger a reconnect loop.

One same-origin stream carries updates. Events use separate POST requests.
Ze’ev checks the session and each component’s permissions before and after
callbacks and once a second while idle. Revocation clears the affected
components. Ending the session clears all of them. An idle stream costs one
session-store load a second, plus one for each component; see
[what the idle checks cost](/docs/live-components#limits). Checks depend on the
server and network making progress. Already delivered HTML cannot be
recalled. An offline browser learns about access loss on reconnect.

Connections rotate after five minutes. By default the browser waits up to
15 seconds for stream traffic or an event acknowledgement. A missed event
reply triggers a targeted remount. If the browser also loses the remount
request, it reconnects the stream. Reconnects use a bounded, randomized
delay. Larger operation budgets raise the transport deadline to the
configured budget plus three seconds.

The lifetime of a component is a good fit for a subscription. Keep durable
records in application storage. Verify permission atomically with each write.

For ordinary forms and in-place feedback, see [Forms](/docs/forms#feedback).
For choosing where application data belongs, see [State](/docs/state).

### Callback and client contract {#contract}

| API | Responsibility |
| --- | --- |
| `mount(Ctx) -> {ok, State}` | Load initial state. `Ctx.live.region` holds the component ID. Subscribe only when `Ctx.live.connected` is true. |
| `handle_event(Name, Fields, State) -> {ok, NextState}` | Optional. Match permitted binary event names and validate the untrusted field map. See [Live components](/docs/live-components#use) for other submission outcomes. |
| `handle_info(Message, State) -> {ok, State}` | Optional. Handle messages sent to this component, usually by rereading saved data. |
| `render(State) -> iodata()` | Return the component’s HTML. Escape untrusted values. |
| `zev_live:components(ModuleOrMap, Routes)` | Declare one module or up to 64 named components. Supply the existing GET and any POST together. |
| `zev_live:components(ModuleOrMap)` | Return just the middleware for routes that already have both methods. |
| `zev_live:component(Ctx)` | Render the only component as HTML. In Mustache use `{{{live}}}`. |
| `zev_live:component(Ctx, Id)` | Render a named component. In Mustache use `{{{live.editor}}}` for the editor. |
| `zev_live:assets()` | Supply the public browser bundle through `static.include`. |
| `zev_live:client()` | Return the explicit JavaScript handler for standalone or existing applications. |

Both mounts retain the session snapshot and omit raw Cookie and Authorization
headers, the request body and `state.form`. `authorize` should read identity
with `zev_session:get/3` and check application permissions. The framework captures
its own `zev_session:guard/1` before trimming that context. That guard reads the
current session version without extending its idle expiry. Successful connection
and event HTTP requests still use the ordinary middleware's idle refresh, including
periodic reconnection. Absolute session expiry remains authoritative. Logout, renewal,
expiry, session data changes, and a session-store failure end the connection;
reload to establish a fresh page and credentials. Session mutations belong in
ordinary HTTP handlers, as the logout route demonstrates.

A stream has an opaque connection ID and increasing render versions.
Each component has an instance number and acknowledges its own events in
order. It waits for the HTTP response and streamed acknowledgement before
sending its next event. The worker rejects repeated or out-of-order numbers.
A delayed event cannot run on a replacement instance. A reconnect creates a
new connection ID and retires the previous owner, even for a half-open
connection.

A bounded registry lookup can find an alive owner on connected,
trusted BEAM nodes when an event POST reaches another node. Those nodes must use
the same application/session namespace and code, a shared session store, and
shared application records. Sticky routing is unnecessary while that owner is
reachable. A reconnect mounts fresh state on the node serving the new stream;
each connected component gets a new process. This guide's memory store is a
single-node demonstration, not that shared storage setup. Retirement across
nodes is best effort: partitions or simultaneous reconnects can briefly leave
multiple owners. Keep mounts repeatable and saves explicit; there is no replay
or durable UI guarantee.

Use stable, unique form and editable-control IDs. `data-zev-change` and
`data-zev-submit` name application events; event names and component IDs use ASCII
letters, digits, `_`, or `-`, up to 128 bytes. Each field name is at most
128 UTF-8 bytes. Callback field values follow the browser's successful controls:

| Submitted field | Value under its binary name in `Fields` |
| --- | --- |
| One text value | UTF-8 binary |
| Repeated name, including a multiple select | List of values in submission order |
| One file | `#{filename => Binary, content_type => Binary, data => Bytes}` |
| Repeated name containing files and text | List containing the corresponding file maps and binaries |

Unchecked checkboxes and disabled controls are omitted. Validate the expected
shape as well as the contents: this editor accepts one binary name and team,
so a repeated value or upload is a validation error. A form with a selected file
uses the browser's native multipart encoding on explicit Save. File contents
arrive as bounded binary data; the application must validate the filename,
reported content type and bytes, authorize storage, and choose a safe storage
location. Never use a browser-supplied filename as a destination path.

Files are excluded from change validation and automatic recovery. A file input
with a stable ID, name, type, and owning form ID can retain its selected file
across ordinary HTML updates, but the client never automatically uploads or
replays it. Passwords and hidden values are also
excluded from draft recovery; server-rendered hidden values remain authoritative.
Removed controls are not recreated. Full reloads discard in-memory drafts;
browser back/forward cache restoration reconnects when the browser retains the page.

For page-specific JavaScript, listen on the root for `zev:connected`,
`zev:updating`, `zev:patched`, `zev:updated`, and `zev:ended`. These events do not bubble;
a document capture listener also receives them. Their detail includes the
connection, `epoch` (browser lifetime), and region ID; patch events include
the render version.

`zev:updating` runs synchronously just before reconciliation.
Its `detail.fragment` is the detached next render. A split-pane
controller uses this event to merge active separator attributes into matching elements before a live patch. This preserves an active gesture without hiding
server updates. Controllers must leave server-owned content and removal
authoritative. Do not retain the fragment or change it asynchronously.
`zev:patched` runs immediately after reconciliation, before draft cleanup and
focus/scroll restoration. Such a controller restores private geometry through
CSSOM and reestablishes capture on a retained separator there. `zev:updated` follows the
existing restoration. Ordinary
widgets can still live outside the region or reinitialize after updates.
There is no
client expression evaluator or automatic script execution from rendered HTML.

### Configure resource limits {#limits}

Set the `limits` application-environment map for `zev_live` in the application's
OTP configuration, usually `config/sys.config`. For example, an entry
`{zev_live, [{limits, #{max_connections => 512, max_connections_per_session => 24}}]}` inside
the file's application list changes those two limits. Preserve the existing
application entries; a complete file is an Erlang list followed by a full stop.
For `bin/zev server`, include `{config, "config/sys.config"}` in the existing
`shell` options in `rebar.config`. For a packaged release, include
`{sys_config, "config/sys.config"}` in its `relx` options. Restart the application
after changing limits so the registry, workers, and clients use the same
configuration.

| Limit key | Default | Meaning |
| --- | --- | --- |
| `max_connections` | `256` | Streams admitted per node |
| `max_anonymous_connections` | `224` | Total minus one eighth rounded down. Set a positive value up to the total. |
| `max_connections_per_session` | `16` | Streams per session on that node |
| `request_bytes` | `1048576` | Entire event request, including multipart overhead; maximum 16 MiB |
| `render_bytes` | `262144` | UTF-8 bytes per HTTP preview and across all components on one stream. Maximum 2 MiB |
| `output_bytes` | `65536` | Outputs used by other components, measured together per source in Erlang’s external term format. Maximum 2 MiB |
| `max_fields` | `256` | Submitted values, counting repeated names separately |
| `field_bytes` | `65536` | Each text value's UTF-8 bytes |
| `upload_bytes` | `524288` | Each uploaded file's bytes |
| `callback_timeout_ms` | `5000` | One component callback and its render, including a preview. Maximum 300,000 ms |
| `max_queue` | `128` | Component queued-message threshold |
| `max_heap_words` | `2000000` | Component heap limit in Erlang words |

All override values must be positive integers; unknown keys fail configuration.
`frame_bytes` is derived as `6 * render_bytes + 65536` to allow JSON escaping;
do not configure it directly. `transport_timeout_ms` is also derived, as the
larger of 15,000 ms and `callback_timeout_ms + 3000`. It bounds the browser
connection, stream inactivity, and event acknowledgement waits. One operation budget covers a mount, event or message and its render.
A failed HTTP preview leaves an empty slot for the connected mount.
A denied preview returns no markup. Keep the
listener's `idle_timeout_ms` (default 15,000) at least as large as the derived
transport deadline when raising the operation budget. For example, a 20,000 ms
operation budget needs `idle_timeout_ms => 23000` or more in `config/0`.
The derived frame bound fits within the SSE transport's 16 MiB ceiling. Align
the listener's `max_body_bytes` with `request_bytes`, and allow
multipart overhead when choosing an upload limit. When raising `max_connections`,
also align the listener's `max_connections` (default 1024) and the `zev_web`
application environment's `max_subscribers` (default 1024), which bounds the
notification service's subscribed processes. Reserve room for ordinary HTTP
connections and other stream subscribers. In the [channels preview](/docs/channels), setting `max_subscribers` on `zev_channels` takes precedence. Restart after changing these settings.
See [Configuration](/docs/configuration) for listener configuration. Raising a
file limit alone cannot bypass the total request or listener limit. Connection quotas apply per node. Measure capacity with your workload.

### Client implementation and maintenance {#client}

The shared asset contains the readable first-party `zev-morph.js` and
`zev-live.js`. It has no separate JavaScript dependency, package manager, or build
step. The updater preserves compatible nodes with stable unique IDs within a
region, including moves between wrappers; the client manages drafts, focus,
selection, scroll, and composition. Duplicate IDs have no identity guarantee.
Changing an element's tag or namespace, or an input's type, name, or form owner,
replaces it.
Script elements remain inert and are replaced even when their IDs match; JSON
data blocks remain readable. Rendered HTML is trusted application output, so use
an escaping renderer for untrusted values.

When you change the editor, repeat the [two-browser check](/docs/live-member-editor#try)
with the same script and server version. Before deploying, check that your host
allows the stream to stay open and delivers updates while the connection is active.
