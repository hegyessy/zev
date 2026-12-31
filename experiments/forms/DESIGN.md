# Who owns an edit?

A librarian is still typing when somebody else saves a new title. Show
both titles. On Save, check the version the librarian actually saw.

[Run the experiment](README.md) or start with [the handlers](example/books.erl).

## Keep the browser’s draft together

The editable controls and the revision they started with belong together.
Leave the elements in the document. The browser keeps the caret, selection,
input method and unsaved text. The application owns the rules, the saved
row, and the meaning of a conflict.

An earlier version of this editor put validation in a connected process. After
a remount it had to recover visible input and separately remember its
original revision. Restoring a draft against a newer hidden revision could
silently overwrite another writer. Keeping the form mounted removes that
recovery step. Nothing here persists a draft across a full page reload.

| Interaction | Application code | What the browser may change |
| --- | --- | --- |
| Open or submit | Ordinary GET and POST | The document |
| Pause while typing | Read-only POST to a separate path | Feedback text |
| Save in place | Same write and error responses | Feedback and the confirmed revision |
| Hear about a save | Independent stream of current titles | The saved title outside the form |
| Volunteer to check the date | A component joins a process group for this book | Its own controls and notice |
| See a different date while checking | The route connects the saved copy to the date check | A comparison in the volunteer’s tab |
| Choose a corrected date or an author | A button offers a value. The page chooses the destination. | One ordinary control, on activation |
| Compare | Native button with its own POST action | A new page showing both versions |

**Stop at checking** for most edit pages. Keep the redirect when a
successful submission ends the task. Add in-place Save for repeated edits.
Sharing is independent. An editor can omit checking, in-place submission,
or the stream. The first useful fact we need to remember between events is a
librarian’s offer to check the date. It should disappear when the
librarian leaves. That gives the process a job and a lifetime.

## The smallest shared interface I would keep

- Render a normal URL-encoded POST form with a stable ID. Give each
  feedback `output` a unique ID. Use `for` for field feedback and leave it
  off the form notice. Use a distinct path for `data-zev-check`. A check
  must remain read-only even if its request header disappears.
- Return HTML from the same renderer for a check, a correction or a
  successful edit. The [script](../../apps/zev_web/priv/zev-forms.js) reads text from matching
  outputs inside that form. It never inserts the reply as live markup.
  A whole page works for 422 and 409. Returning a form for a check repeats
  some markup, but avoids a second renderer or an error format in JSON.
- With `data-zev-submit="inline"`, Save sends the ordinary POST with
  `zev-form: save`. [`saved/3`](../../apps/zev_web/src/zev_enhance.erl) keeps the native 303
  and returns a 200 with `zev-form: saved` for inline requests. Render
  from the actual saved row. Following the redirect could pick up a later
  writer’s revision. Only a confirmed reply can advance the explicitly
  marked hidden revision in place.
- [`zev:browser()`](example/fieldnotes.erl) handles sessions, origin and
  CSRF. The request header only selects rendering. A private catalogue
  would need authorization at the routes and fresh authorization for
  each streamed snapshot. This demonstration is public on loopback.

The HTML is enough to share. [Books](example/book.erl) bind three model
fields and retain invalid date text. [Preferences](example/preferences.erl)
map a wire name to a different attribute, parse an integer and store it
in a session. They have different issue shapes and renderers. Making those
maps identical would add translation work here. If both applications
later need the same conversion policy, extract that policy on its own.

## What owns a connection?

The ordinary page can render just the [date check](example/date_check.erl),
add the [tab count](example/open_tabs.erl) and the [saved copy](example/saved_copy.erl),
or omit all three. The application declares trusted modules and access checks at the route. It chooses placement
while rendering. A browser supplies only IDs from that declaration. An ID
hidden in the template is still requestable. Put authorization on the route
or component and check permission again at the write.

One browser stream carries component updates. Each component has its own
process, event order, callback budget and access check. The stream reads
the latest results without waiting for callbacks. Each replacement gets
a new instance number, so a delayed click from the old process cannot run
on its replacement. If the replacement fails to mount or crashes within
five seconds of the original failure, only that component stays unavailable
until reload.

The ordinary editor keeps working if the component stream disconnects.
Reconnecting mounts the components afresh. This also happens during
normal stream rotation after five minutes. A dropped connection can take
time to detect. The date check is a courtesy signal. Use storage for a
lasting assignment. If two areas must update together, render both from
one component. The surrounding page can be as small as a layout and that
component. Its route, layout and HTTP response work the same either way.

## Which changes belong together?

Everyone looking at this book should see the saved title and know that
someone offered to check the date. Only the volunteer’s tab needs to see
whether the saved date differs from the one they started checking. Two
tabs can belong to the same person and start at different times.

[The route](example/books.erl) connects one output to one input. The date
check also works alone on the catalogue card. The saved copy can follow
the book without a date check. Neither module needs the other’s name, PID
or lifetime. Removing the input leaves the two independent behaviors intact.

Capture the date when the volunteer starts. Capturing it on delivery would
miss a save between the click and delivery, and would lose the comparison
on a panel restart. If the initial read fails, the offer waits for a retry
by the volunteer. A later read failure leaves the starting date intact.

Inputs describe current state. A slow panel can skip changes, and reverting
to the starting date clears the warning. A replacement panel receives the
current input before rendering. Losing the date check clears the input.
The processes render independently, so the two areas can briefly disagree.
Use one component for a single coordinated render and storage for a history
of changes.

## Who can edit the draft?

A comparison follows the saved book. Accepting a date or a person is a
single decision. Refreshing the results or reconnecting a component must
never repeat that edit.

The [layout](priv/views/layout.mustache) names one destination per panel
with `data-zev-choices-for`. The [forms script](../../apps/zev_web/priv/zev-forms.js)
listens on the panel, so new buttons work after a render. Static choices
work the same way. The form and both panels keep their own responsibilities.

[`zev_enhance:choice/2`](../../apps/zev_web/src/zev_enhance.erl) gives each
button an ID based on its group and value. If a result disappears, another
person cannot inherit its keyboard focus and accept an unintended Enter press.

**An ordinary select holds both parts of a choice.** The label distinguishes
two people called Mira Chen. The value identifies one [author](example/author.erl).
The book form sends only the ID for this field. The catalogue supplies the
label again on a fresh edit, comparison or catalogue card.

The form starts with a short list. Assigning an ID absent from a select
leaves `selectedIndex` at `-1`. The browser then omits the field and the
store keeps the old author. In that case the script adds one option using
the button text and ID. The last two arguments to `new Option` leave the
reset default alone (`false`) and select the new option now (`true`).
An empty select has no default. Without one, Reset would select the
first option added. A hidden, disabled default keeps that field out of
the submission after Reset. Choosing an explicit blank still clears it.
The existing input event handles checks and edits made during Save.

**The two search paths share a query.** The native action carries the
draft and original revision in a separate POST form. Search, Back and
choosing a person never write. In Choose, the component receives only
its own query. Posting the book on selection also worked in an experiment,
but the navigation cleared the query and ended the volunteer’s date check.
Applying the choice locally preserves both.

The example stores a case-folded, normalized copy of each catalogue
label for substring search. Each search returns at most four matches.
The result limit bounds how many rows reach the component. The database
may still scan the catalogue. Authors are seeded separately from books,
so someone can appear in search before receiving a first credit.

**Save checks the relationship.** The preview can check the shape of
an ID without a connection. A deleted author causes a reference error
on write. The book has one reference, so the handler can put that error
beside Author. A private catalogue would also need to check permission
to assign that person at Save.

## What changed under test

**A preview has limits.** The date and title rules here depend only on
the submitted fields, so a model-level check works while the pool is full.
Binding a module previews a new record. An edit with transition rules,
required fields outside the form or defaults that depend on the original
needs a different preview, such as binding the actual row. The write
always reloads the book, checks its revision and revalidates against that
row. The store checks the revision again at the update.

**A save and a check age differently.** Suppress late checks. Allow one
write in flight. If the user keeps typing, keep that text and take only
the revision of their confirmed write. A lost acknowledgement leaves the
old revision and prompts review. Never resubmit automatically. The
[browser tests](test/browser_test.ts) hold a real commit response until
another editor saves, then prove the next Save conflicts. They also drop
a response after the write and verify the stored title independently.

**Comparison deserves its own action.** The title stream is advisory.
A separate native `formaction` sends the draft to a read-only handler.
The page shows the title, author and date from one saved row alongside
the draft. The author list includes both choices, so the librarian can
keep the saved author and their own title. Only an explicit Save applies
the edit against that row’s revision. If a third writer intervenes,
compare again. This path needs no extra client code.

**Three tabs need room to save.** Share uses a standalone text stream.
Keeping that stream alongside Team’s component stream used six HTTP/1.1
connections in three tabs in the same Chromium profile. Save stalled.
Team now delivers the saved title as a read-only component on the same
stream as the other two. The notification and database read are unchanged.
In both browsers three tabs now see the write and keep their own drafts.
One stream per page still counts against the browser’s connection limit.

**Six listeners can exhaust two database connections.** A save wakes all
the title readers at once. Even the writer’s redirected GET can hit a full
pool after the POST succeeded. Book reads wait 3, 8 and 20 ms on successive
`busy` replies. If the pool stays busy, the page returns 503 and the title
stream stays open for the next notification or heartbeat. Writes run once.

Leaving during a live mount can stop both the author search and the saved
copy while they hold connections. The pool retires those connections and
starts replacing them after 250 ms. On `unavailable`, a read waits 300 ms
and tries once more. This lets the next ordinary GET open the book even
when it follows the cancelled mount immediately.

The browser test exercises six readers and three changes without
reconnecting. At higher fan-out, measure the cost of one read per subscriber
before adopting this approach. Notifications are local and can coalesce.

## Boundaries

The script handles fixed scalar forms and text feedback. File and
password controls, alternate submission targets and non-URL-encoded
forms retain native submission. Sensitive forms should opt out of
automatic checks. A freshly loaded page, a session rotation, an offline
draft, a rich preview and simultaneous editing of one field each need
separate decisions. The ordinary script ships in `zev_web` and
requires no live dependency. Independent components use the existing
`zev_live` package and client. This example assumes static placement
at page load. Avoid nested forms or components and give every control
a unique ID.
