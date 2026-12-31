# How far can a form go?

Start with [the book editor](example/books.erl). A librarian enters
`2025-02-29`. We can point out the impossible date after Save or while
they type. Both versions should save the same way.

Keep the draft and its original revision in the browser. Add a live
component when two librarians need to see who is checking the date
*before* anyone saves. The same component also works on the read-only
[catalogue card](example/books.erl). See [the design notes](DESIGN.md)
for the trade-offs.

## Try it

From the Ze’ev repository root with OTP 28, rebar3 and a C compiler, run

```sh
ZEV_TAILWIND_SKIP=1 rebar3 compile
escript experiments/forms/run
```

Open [the local editor](http://127.0.0.1:4462/). Set `PORT` to use a
different port. The runner creates a temporary SQLite catalogue and
memory sessions. Press Return in the terminal to stop and discard them.
The compile command skips the unrelated documentation stylesheet.

Use the six links above the editor. Each opens a fresh page on the
same book, so finish your edit before switching.

| Stage | Try this | What changes in the app |
| --- | --- | --- |
| 1. Form | Save with the date `2025-02-29`, then correct it to `2024-02-29`. | A GET and a POST. No script. |
| 2. Check | Enter the impossible date and pause. Clear it and save. | One read-only POST and a form attribute. Save still navigates. |
| 3. Save | Change the title, save, edit again and save again. | The same POST can acknowledge a write in place. |
| 4. Share | Leave a draft here. Open another tab from the saved title and save a different title there. | A separate output subscribes to the saved title. |
| 5. Team | Choose **I’ll check the date**. Open another tab and save a different date there. | The first tab compares dates. The other sees your offer. Three components share one stream. |
| 6. Choose | Take the corrected date into your draft or find an author by name. | The page connects the panels to a text input and a select. Only the librarian’s choice changes a field. |

After the Share exercise, save the first draft. The server reports a conflict. Choose **Compare
with saved copy**. Edit the draft and choose **Save my version**, or
**Discard my draft** to load the saved book. Another change during
comparison will cause another conflict. Compare works at every stage,
including with JavaScript disabled.

## Read the views

The [form](example/book_form.erl) calls `actions(State, Ctx)` for the
children of one `div`. In review, the function returns two siblings.

```erlang
actions(review, Ctx) ->
    [
        ?Button(#{type => ~"submit"}, ~"Save my version"),
        ?A(#{href => fieldnotes:action(Ctx)}, ~"Discard my draft")
    ];
```

Removing the brackets would leave only the link. To try the compiler
feedback without starting a server, run `escript experiments/forms/run check`
after compiling Ze’ev. The compiler points to the discarded button.
Restore the brackets and expect `Compiled 10 modules.`

[Author search](example/author_search.erl) returns a list of buttons and
an optional hint. A comprehension with just a condition renders the hint
once or contributes `[]`. The strict generator `<:-` requires an ID on
every author row. A malformed row fails at the view. The [saved
copy](example/saved_copy.erl) renders a title and a comparison as one list.

## The changes in application code

[The model](example/book.erl) declares editable fields once. An invalid
date stays in `values` exactly as typed. A blank date clears it. A missing
date leaves the stored value alone.

```erlang
bind(Source, Fields) -> zev_model_form:bind(Source, [title, author_id, published], Fields).
```

[The renderer](example/book_form.erl) starts with ordinary inputs and
named `output` elements for feedback. The walkthrough adds attributes
as the reader switches stages.

```erlang
events(1, _) -> #{};
events(2, Base) -> #{'data-zev-check' => <<Base/binary, "/check">>};
events(_, Base) -> (events(2, Base))#{'data-zev-submit' => ~"inline"}.
```

The new check route only renders the result. This model can validate the
submitted fields without reading a book.

```erlang
check(#{state := #{form := Fields}} = Ctx) ->
    Form = book:check(Fields),
    zev_http:html(book_form:render(Ctx, Form, revision(Fields), checked)).
```

For in-place saving, mark the hidden revision with `data-zev-revision`.
In the successful branch of the existing handler, replace the redirect
with a choice between a redirect and the form for the exact row just saved.

```erlang
zev_enhance:saved(Ctx, fieldnotes:action(Ctx), fun() ->
    book_form:render(Ctx, book:form(Saved), book:revision(Saved), saved)
end)
```

For sharing, publish `zev_events:publish({book, Id})` after a successful
write. The [title route](example/books.erl) uses `zev_sse:response/2` to
reread the current title. [The layout](priv/views/layout.mustache) puts
the result outside the form.

```html
<output id="latest" data-zev-stream="{{data.base}}/title">Waiting for the saved copy…</output>
```

Stages 2–4 use the [form helper](../../apps/zev_web/src/zev_enhance.erl)
and [browser script](../../apps/zev_web/priv/zev-forms.js) in `zev_web`.
They work without starting `zev_live`. This runner starts both libraries
so you can compare all six stages.

## Add a component

[The routes](example/books.erl) already run behind `zev:browser()` and
the middleware that looks up the book ID. Start with **View catalogue card**.
The card has a GET handler and no Save handler. Declare one component.

```erlang
zev_live:components(date_check, [
    {get, ~"/books/:id/card", fun card/1}
])
```

In the card's Mustache template, put `{{{live}}}` where the date check
belongs. The page handler has no live code. Ze’ev supplies the POST for
live traffic at the same URL. In Erlang, `zev_live:component(Ctx)` returns
the same HTML as iodata.

On the editor, name the components. Start with three independent components.
The existing GET and Save handlers stay as they are.

```erlang
Team = #{
    ~"date" => date_check,
    ~"tabs" => open_tabs,
    ~"copy" => saved_copy
},
zev_live:components(Team, [
    {get,  ~"/books/:id",         fun edit/1},
    {post, ~"/books/:id",         fun save/1},
    {post, ~"/books/:id/compare", fun compare/1}
])
```

Place each component once. [The layout](priv/views/layout.mustache) puts
`{{{live.tabs}}}`, `{{{live.date}}}` and `{{{live.copy}}}` beside the form.
In Erlang, use `zev_live:component(Ctx, ~"date")` for a named component.

[Fieldnotes](example/fieldnotes.erl) includes `fun zev_live:assets/0`,
loads `zev-live.js` once on pages with components, and supervises an Erlang
process group named `book_edits`. [The date check](example/date_check.erl)
joins a group for this book when someone volunteers. **I’m done checking**
leaves it. The process exiting has the same effect. [The tab count](example/open_tabs.erl)
counts Team tabs, including this one. [The saved copy](example/saved_copy.erl)
subscribes to the same notification as Share with `zev_events:subscribe/1`.
It calls `zev_events:acknowledge/1` before reading the book again. Both
read-only components work without a browser event handler.

Volunteer on the card and the editor sees it. The components never read
or submit a draft. Two people can volunteer at once and either can still
save. An offer ends with its process, including when Ze’ev rotates the
connection after five minutes. Use storage for a lasting assignment.

## Connect two components

“Tell me if the saved date changes while I’m checking it.” Only the tab
that volunteered needs this comparison. In [the Team route](example/books.erl)
change one entry to connect the two components.

```diff
-    ~"copy" => saved_copy
+    ~"copy" => #{
+        module => saved_copy,
+        inputs => #{watch => {~"date", checking}}
+    }
```

[The date check](example/date_check.erl) reads the saved date when you
volunteer. Its current value is `{published, Date}` while you check and
`none` when you finish. An empty date means “No date” and can be checked too.

```erlang
outputs(#{checking := Value}) -> #{checking => Value}.
```

[The saved copy](example/saved_copy.erl) receives the value under its own
name, `watch`. It rereads the book in case someone saved in the meantime.

```erlang
handle_info({input, watch, none}, State) ->
    {ok, State#{watch := none}};
handle_info({input, watch, {published, _} = Watch}, State) ->
    refresh(State#{watch := Watch});
```

On a fresh catalogue, open [Team](http://127.0.0.1:4462/books/1?step=5) twice.
In the first tab, type `2024-03-02` and volunteer without saving. In the
second, save `2024-03-01`. The first tab shows **When you started** as
`2024-02-29` and **Saved now** as `2024-03-01`. Its field still says
`2024-03-02`. Choose **I’m done checking** to clear the comparison.
Save still detects the conflict.

## Choose between two people with the same name

Start with [Form](http://127.0.0.1:4462/books/1?step=1) on a fresh catalogue.
Type a title and select **Mira Chen · Historian**. Choose **Find another
author**, search for `Chen`, and choose **Mira Chen · Poet**. You return
to your unsaved title with the poet selected. This works with scripting off.

The [book](example/book.erl) has one optional reference to an
[author](example/author.erl). The form sends `author_id`. A blank option
clears the reference. Leaving the field out keeps the existing author.

```html
<select id="author" name="author_id">
  <option value="">No author</option>
  <option value="2">Mira Chen · Historian</option>
  <option value="3" selected>Mira Chen · Poet</option>
</select>
```

This abbreviated example shows the two catalogue IDs. The form starts
with three suggestions plus the selected author if needed. Both versions
of [search](example/author_search.erl) show up to four matches by name or
description, including people with no books yet.

### Choose without leaving the page

Open [Choose](http://127.0.0.1:4462/books/1?step=6). This starts a fresh edit.

1. Enter a title and `2024-03-02`. Choose **I’ll check the date**.
2. Search for `Chen` and choose the poet. The same form now contains the
   poet’s ID. The search and the date check both stay open.
3. Choose **Open another tab**. Select the historian, change the date
   to `2024-03-01` and save in that tab.
4. Back in the first tab, choose **Use this date in my draft**.
   The author stays on the poet. Choose **Save book**.
5. The original revision still detects the other save. Choose **Compare
   with saved copy**. The draft still has the poet selected. You can
   switch to the saved author and keep your own title.

The [layout](priv/views/layout.mustache) connects each panel to a field
by ID. These are the two connections in Choose.

```html
<section data-zev-choices-for="author">{{{live.authors}}}</section>
<aside data-zev-choices-for="published">{{{live.copy}}}</aside>
```

[Author search](example/author_search.erl) offers an ID. The [saved
copy](example/saved_copy.erl) offers a date or an empty value to clear it.
Each component supplies a group name for unique button IDs.

```erlang
?Button(zev_enhance:choice(~"person", Id), author:label(Author))
```

```erlang
?Button(zev_enhance:choice(~"date", Now), action(Now))
```

The page loads only `zev-forms.js` and `zev-live.js`. The forms script fills
the field and focuses it. When an author is missing from the initial list,
the script adds an option with the button text as its label. A changed
value sends one ordinary `input` event. The existing check runs. Only Save
writes the book.

## A different form

Open **Preferences**. Enter a name and a loan period. The preview
shows both before you save. [This handler](example/preferences.erl) uses
`zev_form` and a session, and [the form](priv/views/preferences.mustache)
uses Mustache. It shares the same script and has no revision or stream.

## Run the checks

From the same repository root after compiling, run

```sh
escript experiments/forms/run test
```

[Fourteen EUnit tests](test/forms_tests.erl) exercise routes, CSRF, validation,
author references, native lookup, pool exhaustion, cancelled reads, comparison
and session changes.

For [the browser tests](test/browser_test.ts), use Deno 2 and the
repository’s Playwright browsers. The first command installs them if needed.

```sh
(cd tools/browser && deno task browsers)
escript experiments/forms/run browser
```

Expect twenty-four scenarios each in Chromium and WebKit. One kills the volunteer
process while a save reply is in flight. Another drops the connection and
checks that a stale edit still conflicts after reconnecting. A third opens
three Team tabs in one browser session and saves while all three listen.
Another stops the live application entirely, checks and saves the book,
then restarts the components while the librarian types a new draft.
Two volunteers in the same browser also check different starting dates
while the saved copy restarts in one tab. The choice tests cover namesakes, a missing author, keyboard focus,
mobile reset, either framework script failing and a choice during Save.
Static buttons also fill a plain form without the live client.
The server uses an ephemeral loopback port and a new catalogue. Set `ZEV_FORM_VISUALS` to
an absolute directory to capture desktop and narrow Chromium screenshots.
