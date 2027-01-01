A live component lets an Erlang process update part of an ordinary page. Add a second greeting to the Hello page and watch it change as you type. The original greeting still shows the name from the address.

## Add it {#add}

Finish [Your first app](/docs/getting-started), including the Hello page and its test. Stop the server and generate a greeting from the `fieldnotes/` folder.

@snippet live_greeting_setup "Terminal · fieldnotes/"

The first command previews the files. The second creates `src/fieldnotes_greeting_live.erl` and its test. It adds the optional packages, browser sessions, CSRF protection and the client asset, preserving compatible settings. Your routes, templates and layout stay as they are. Use OTP 28 or later with matching framework and CLI versions. For custom routing or configuration see the [generator options](/docs/cli#generate-live).

### Place it on the Hello page {#components}

In `src/fieldnotes.erl`, remove the GET for `/hello/:name` from the route list. Keep the home route. Append `++` and the expression below after the list’s closing `]`, before the final period of `routes/0`. This puts the Hello route back with browser sessions and a matching POST for live updates.

@snippet live_component_routes "src/fieldnotes.erl · Hello route"

Leave `src/fieldnotes_hello_page.erl` alone. In `priv/views/hello.mustache`, add the component under the existing paragraph.

@snippet live_component_template "priv/views/hello.mustache · append"

`{{{live}}}` renders the declared component. Include the client script once per document. If the layout already loads it, add just the first line. For a page rendered in Erlang, `zev_live:component(Ctx)` returns the same HTML as iodata.

The route now uses a browser session. Replace the Hello test with one that makes a request with an in-memory session.

@snippet live_component_test "test/fieldnotes_hello_page_tests.erl"

Run `bin/zev test`, then `bin/zev server --port 4000`. Open [Hello, Ada](http://127.0.0.1:4000/hello/Ada). Type `Lin`. The heading stays “Hello, Ada.” and the greeting becomes “Hello, Lin.” Stop with `q().`

## Use it {#use}

The greeting listens for input from its own form. Here `?Form` takes an attribute map and a [list of children](/docs/html#use). The `case` expression chooses the text to display.

@snippet live_greeting "src/fieldnotes_greeting_live.erl"

- `mount/1` sets up state for the initial HTML, then runs again in the connected process. `Ctx.live.region` is the component name (`main` by default). The greeting uses it for unique form and input IDs, so two copies can share a document. Subscribe to changes only when `Ctx.live.connected` is true.
- `handle_event/3` receives an event name, untrusted fields and the current state. Check the names, shapes and values. Omit this callback for a read-only component.
- `handle_info/2` is optional. Use it to respond to Erlang messages, for example by rereading a shared record.
- `render/1` returns HTML after mount or a state change. Here `zev_html:render/1` escapes the name. Returning unchanged state skips rendering. Keep IDs stable and unique so typing and focus survive updates.

When Live reorders elements with stable IDs, browsers with `moveBefore()` can preserve focus, selection and open overlays during the move. Without that method, Live can keep a focused field attached during a reorder within one list by moving its siblings. If moving them could disturb an embedded frame or another sensitive element, Live falls back to restoring focus and selection. Your controller still owns reopening dialogs and popovers. In every browser, if your controller opened a dialog and it should stay open, copy its `open` attribute to the matching incoming dialog during `zev:updating`.

### Leave a detail page after deleting a record

In a book editor, return `{replace, ~"/books"}` from `handle_event/3` after a successful delete submission. The browser loads the list and Back skips the deleted detail page. Choose the path in Erlang after the write succeeds. For a rejected delete, return `{ok, StateWithErrors}` to keep the form visible.

Keep the browser script and server on the same version. Use one leading slash and an optional query. Percent-encode non-ASCII text. The path must fit in 2048 visible ASCII bytes and contain no backslash or fragment. An invalid destination returns HTTP 409. The browser waits for both the event response and acknowledgement before navigating. A later render, reconnect or change event cannot repeat the navigation.

### Test a connected form

Add this test beside `page_test/0` in the Hello example.

@snippet live_connected_test "test/fieldnotes_hello_page_tests.erl · append"

Run `bin/zev test`. The test checks the initial page, connects only the `main` region and waits for “Hello, Lin.” The helper finds the form by ID and reads its `data-zev-change` event name. Supply editable fields on every call. For a private page, pass the client returned by sign-in.

To test a submission, pass the latest render to `zev_test_live:submit/3`, for example `zev_test_live:submit(Next, ~"greeting-main", #{~"name" => ~"Ada"})`. Expect `{ok, Updated}` with “Hello, Ada.” in `zev_test_live:html(Updated)`. A replacement returns `{replace, Path}` without following it. A rejected request returns `{error, Status}`. The stream closes when the callback ends. Use browser tests for history, focus and draft recovery.

### Keep ordinary forms

Declare an existing POST together with its GET in `zev_live:components/2`. Normal submissions still run your original handler. For a GET alone, the helper adds a POST for the client at the same path. When you already group both routes behind `zev:browser()`, you can instead add `zev_live:components(Module)` to the group’s middleware. Put shared access checks and record lookup before the component middleware.

### Fill the body or use several components

For a greeting on its own URL, the same two template lines can be the entire body. Starting in a fresh app, `bin/zev g live greeting --path /greeting` generates that template and this route.

@snippet live_greeting_routes "src/fieldnotes.erl · optional host"

To use the greeting twice, give each copy a name. Append this expression to `routes/0` with `++` and create the template.

@snippet live_twice_routes "src/fieldnotes.erl · two copies"

@snippet live_twice_template "priv/views/twice.mustache"

Open `/twice` and type a different name into each form. Each copy has its own state and event order. In Erlang place the first with `zev_live:component(Ctx, ~"first")`. Each slot renders only when used. Place each ID once and keep forms and component roots separate.

Here the [member editor](/docs/live-member-editor) places two components in Erlang. Its layout takes the same HTML it takes on the sign-in route.

@snippet live_routes "src/live_members.erl · named components"

### Connect two components

Keep controls in one component when they must update together. If two components work independently and one needs a current value from the other, connect them with an input. They still render separately.

In the [book editor example](https://github.com/hegyessy/zev/tree/main/experiments/forms), you volunteer to check a publication date. If someone saves a different date, you want to see both. The date check remembers the saved date when you start. The saved copy already listens for changes to the book. Connect them in the route.

@snippet live_component_inputs "books.erl · Team"

`date_check:outputs/1` returns `#{checking => {published, Date}}` while you check. In the same tab, `saved_copy:handle_info/2` receives `{input, watch, {published, Date}}`. The panel compares that date with the latest saved date. Choosing **I’m done checking** sends `none` and clears the comparison. Each tab has its own starting date.

Use inputs for current values. A replacement receives the latest value and a slow receiver can skip intermediate changes. Keep writes in explicit actions. For limits and access checks see `h(zev_live, components, 1).`

### Offer a choice to an ordinary form

The librarian can accept the corrected date or choose an author. The page [loads the forms script](/docs/forms#feedback) and names each destination by its field ID.

@snippet live_form_choices "priv/views/layout.mustache · beside the book form"

The author component renders a [choice button](/docs/forms#choices) for each result. The date component uses the same helper. Choosing a value changes one field locally. A reconnect never repeats that edit. Only Save writes the book.

## Keep typing during a slow search {#slow-reads}

Suppose someone searches for `Lake`, then changes their mind and enters `Hill`. They should see the new search straight away, even if the first lookup is still running. Keep a quick local lookup inside `handle_event/3`. When a read can hold up the next edit, let an Erlang process do it and return the loading state immediately.

### Try a public title search

Stop the server after [adding the greeting](#add). In `fieldnotes/src/fieldnotes.erl`, append `++` and this expression before the final period of `routes/0`. Keep the other routes.

@snippet live_search_routes "src/fieldnotes.erl · append to routes/0"

Create the template and component below. The half-second delay in `lookup/1` makes a slow service easy to see. The three titles are public.

@snippet live_component_template "priv/views/search.mustache"

@snippet live_search "src/fieldnotes_search_live.erl"

Run `bin/zev server --port 4000` from `fieldnotes/`. Open [the search page](http://127.0.0.1:4000/search).

1. Type `Lake` and immediately replace it with `Hill`. Expect “Looking for Hill…” followed by “Hill walk”. Clear the field to ignore the pending answer.
2. Enter `fail` for an error or `timeout` to let the timer stop the read. Then enter `Lake`. Expect “Lake walk, Lake birds”. Matching is case sensitive.

### Keep only the latest request

`spawn_monitor/1` starts a worker and gives the component a [monitor](/docs/glossary#monitor). When the worker exits, Erlang delivers its exit reason in a `DOWN` message. Here a successful exit carries a small result. The component checks both the process ID and the monitor reference so an unrelated message cannot finish the search.

The component keeps one running read and the newest input. If the input changes, `search_again` tells `handle_info/2` to ignore the old answer and start the latest search. Intermediate searches never start. The new answer can still wait for the old read. The 1.5 second timer starts **per running read**.

The worker has its own timer and no link to the component. On disconnect the pending request disappears. The active read can finish or time out. A fresh mount cannot receive its answer, though [draft recovery](#limits) can start a new search. Use this pattern only for reads. Never replay a save.

### Adapt it to a database

Borrow the [pool connection](/docs/state#limits) inside the worker. Killing a borrower retires the connection. Usually let it return normally and ignore the obsolete answer. Bound the query and result size. Allow time for checkout and the database operation before the worker timeout. In `lookup/1`, turn a successful response into display text. For `{error, busy}` or `{error, unavailable}`, call `error(Reason)` with `busy` or `unavailable`. The worker catches the error and the page shows “Search failed. Try again.”

For private data, use [current access checks](#limits). Scope the query to the signed-in user. Recheck permission before displaying the result and clear it when access changes. If permissions can change and return, track a [grant](/docs/glossary#grant) with the request. Keep private records out of exit reasons.

## Share updates across tabs {#shared}

A service dashboard counts every request. Each tab watches one feed and only needs the latest count. Use `zev_events` to wake readers, add `zev_batch` when updates come in bursts, and use `zev_presence` if you also need to know who is watching. All three modules come with `zev_web`. In the source preview they also work independently through [channels](/docs/channels#server). Live keeps its usual POST and event stream.

**Source checkout.** These examples use the current Ze'ev source. From the repository root with OTP 28, run `rebar3 compile`, then `erl -pa _build/default/lib/*/ebin`. Paste each block once in the same fresh Erlang shell. The shell plays both the counter and a connected tab so you can see the order of operations.

### Watch one feed

A [topic](/docs/glossary#topic) identifies the data that changed. Subscribe **before** the first read so a change during the read can wake you. The last line returns `10`.

@snippet live_topics "Erlang shell · start watching Edge"

In a Live app, subscribe in `mount/1` only when `Ctx.live.connected` is true. Keep `Signal` in the component state. A process can have one subscription covering 1–16 distinct topics. The web application already starts the notifier.

### Group refreshes

Count two requests and send one notification. With `zev_batch:new(mailbox)`, the first `mark/1` sends a message to the counter's own [mailbox](/docs/glossary#mailbox). An ordinary Erlang server handles requests already waiting there before it reaches that message. Here the shell records both requests before handling the message. Expect `12` at the end.

@snippet live_batch "Erlang shell · record both requests and refresh once"

In an app, commit each request and reply separately. Keep the returned batch in the counter's state, even on `wait`. Pass `{timeout, Ref, zev_batch}` to `zev_batch:handle_info/2` in that same process. On `flush`, publish once for each affected topic. Keep that set of topics in your own state and clear it after publishing. Keep [access changes](/docs/channels#grants) separate.

Choose the timing by changing only the argument to `new`. Mailbox grouping adds no fixed delay and sets no maximum refresh rate. A quiet counter may publish every change. Use `zev_batch:new(20)` to wait 20 ms from the first change, `zev_batch:new(16, leading)` to announce the first change immediately and group later ones, or `zev_batch:new(0)` to announce every change.

The reader handles `zev_events_changed` in its own `handle_info/2`. Acknowledge **before** rereading. Until then, multiple publications share one wakeup. The notification carries no data or history.

### Switch without reconnecting

After checking that the viewer may read the API feed, replace the topics and immediately read its count. Expect `20`.

@snippet live_switch "Erlang shell · switch from Edge to API"

Keep the same signal. A notification from Edge might already be on its way. Acknowledge it and read the **current** feed. If replacement returns `{error, unavailable}`, keep the old selection. A subscription ends when its owner or the notifier exits. A standalone subscriber can monitor the returned hub process and subscribe again after restart.

### Notice when a tab leaves

Try this block independently. A [process](/docs/glossary#process) stands in for a tab. Its process identifier (PID) stays the same when the feed changes. The dashboard keeps one [monitor](/docs/glossary#monitor) for that PID.

@snippet live_presence "Erlang shell · track the last feed and departure"

Expect `{api, 0}`. The owner can now refresh the API viewer count. In a server, take the PID from the caller, store the returned map, and ignore unrelated monitor messages. Call `zev_presence:remove/2` if the tab leaves while its process stays alive. Two tabs can belong to one person. Neither presence nor batching needs a running web server.

These updates stay on one Erlang node. Keep records in storage if they must survive a restart. For a complete application with a shared record and private drafts, see the [Live member editor](/docs/live-member-editor). Exit the shell with `q().`.

## Update a list without resending every row {#rows}

A support inbox has 120 tickets. A colleague moves the last one to the top while you type a reply. Keep the ticket's ID stable so the browser can keep your draft with the right ticket. Pass the new order to `zev_live:rows/3`. Live can reuse rendered rows and send the browser only the new text and instructions to copy unchanged parts.

**Source checkout.** From the repository root, run `rebar3 compile`, then `erl -pa _build/default/lib/*/ebin`. Try two tickets in the Erlang shell.

@snippet live_rows "Erlang shell · reorder the inbox"

Expect ticket 8 before ticket 7. The title contains `&lt;search&gt;` in the HTML because the row renderer escaped it. Only pass trusted, already rendered markup to `zev_html:raw/1`.

In your component's `render/1`, use the body of `List` with the current authorized tickets. The shell just renders HTML. In a connected worker, Live remembers the last inputs and result for each key. Give each list its own scope, the first argument. The example assumes one inbox and one audience. For private tickets include the workspace, viewer and current grant in that scope. Recheck access before building the list, even when the key already exists.

- Use a unique key for each ticket and a unique HTML ID for each row. Put all display data in the input, including available actions. The row function must return the same HTML for the same input and captured values.
- Change the order to move a ticket. Omit a ticket to remove it. A new key inserts a row. Insert each rendered block intact, in call order. The browser still receives a complete fragment in `zev:updating`.
- Keep a normal list comprehension for small lists or when most rows change together. The cache costs memory in each worker. The component can use up to 2,048 rows across all lists within the ordinary rendering budget. See `h(zev_live, rows, 3).` for the cache limits.

For an ordinary Erlang process that owns its own cache, try `h(zev_live_rows, render, 3).` in the same shell. Neither API requires channels or a shared cache service. Serve the matching Live client to enable range copies. Older clients continue to receive ordinary updates.

## Limits {#limits}

A browser can request any declared ID. For a private component use `#{module => Module, authorize => fun allowed/1}` as the value for that ID. Check current permission whenever the callback runs and again as part of the write. Losing permission clears that component. Losing the session ends access to all of them.

While a stream is open, Ze’ev repeats these checks once a second, even when nothing happens. Signing out, an expired or renewed session, or a lost permission then ends access at the next check. Each check reads the session from the [session store](/docs/sessions) once, with the store’s `load` operation: one load a second for the stream and one more a second for each component on it. An idle page with one component costs 2 loads a second; with three components, 4. At the default limit of 256 streams per node, one component each, that is about 512 loads a second while every page sits idle. These checks never extend the session’s idle lifetime. The rate is fixed, so size the session store for your stream limit.

One stream carries updates for the document. Each component has its own process, event order and access checks. A crash remounts just that component. A replacement that fails to mount or crashes within five seconds of the first failure stays unavailable until reload.

A reconnect, including rotation after five minutes, mounts fresh state and revalidates eligible typing. Saves never replay. Keep records in storage and reread them if the reply to a save was lost. The [member editor](/docs/live-member-editor#limits) explains callback budgets, connection limits and draft recovery.

## Go further {#next}

- [Fieldnotes, a live greeting](/docs/fieldnotes-live) uses a single component as the body of an ordinary template.
- [Live member editor](/docs/live-member-editor) separates a private draft from a shared saved summary.
- In the Erlang shell, try `h(zev_live, components, 2).` and `h(zev_live, component, 1).`
