-module(zev_enhance).
-moduledoc """
Optional browser enhancements for ordinary forms.

Load the deferred script from `assets/0` once per page. Use `choice/2` to
offer values for a text field or single select, even on a plain form.

For feedback on a URL-encoded POST, give the form and each feedback
`output` a unique, stable id. Use `for` on field messages and leave it off
one output for the form notice. Opt in to either or both behaviors.

- `data-zev-check="/books/1/check"` sends the fields to a separate, read-only
  POST path after typing pauses. Return the form as HTML.
- `data-zev-submit="inline"` posts to the normal action. Use `saved/3` on
  success. Return the same form with status 422 for invalid input or 409
  for a conflict. A whole HTML page containing that form also works.

The script copies matching output text, keeping the draft in place. For
optimistic concurrency, mark a named hidden input with `data-zev-revision`.
Only an acknowledged save advances it. The handler still owns validation,
authorization, CSRF protection and checking the revision at the write.

Use same-origin URLs and fixed scalar fields. File and password forms stay
native. A separate `output` with `data-zev-stream="/books/1/title"` displays
text from server-sent message events independently of the form. The script
leaves forms and outputs inside `[data-zev-live]` alone.
""".
-compile(warn_missing_doc).
-export([assets/0, choice/2, saved/3]).

-doc """
Returns `zev-forms.js` from the installed `zev_web` application's `priv`
directory as a map from logical name to script bytes.

In a `zev` application, configure
`static => #{include => [fun zev_enhance:assets/0]}` and load the script once
with `defer` using `zev_assets:url(Ctx, ~"zev-forms.js")`.
""".
-spec assets() -> #{binary() => binary()}.
assets() ->
    Dir = code:priv_dir(zev_web),
    {ok, Script} = file:read_file(filename:join(Dir, "zev-forms.js")),
    #{~"zev-forms.js" => Script}.

-doc """
Returns button attributes for offering `Value` to an ordinary field.
Give each set of buttons on the page a unique, nonempty `Group`. Use a
distinct value per button. The pair gives the button a stable ID so
keyboard focus follows the same choice when results change. Integer
values become decimal text.

```erlang
?Button(zev_enhance:choice(~"person", Id), author:label(Author))
```

Place the buttons inside a page element with `data-zev-choices-for="author"`,
where `author` is the ID of a text input or single select. Keep that element
and the field outside live components. The buttons can be static or rendered
by a component inside the element. The script from `assets/0` marks the
element with `data-zev-choices-ready` when it attaches the listener.

Choosing a value focuses the field and sends one bubbling `input` event
if the value changes. A missing option uses the button text as its label.
Reset restores the original value. An initially empty select is omitted
from submission again after Reset. Disabled options and disabled or
read-only fields ignore choices. Choosing never submits the form.
Validate the value and check permission on Save.
""".
-spec choice(binary(), binary() | integer()) ->
    #{type := binary(), id := binary(), 'data-zev-choice' := binary()}.
choice(Group, Value) when is_integer(Value) ->
    choice(Group, integer_to_binary(Value));
choice(Group, Value) when is_binary(Group), Group =/= <<>>, is_binary(Value) ->
    Id = <<"choice-", (uri_string:quote(Group))/binary, ":", (uri_string:quote(Value))/binary>>,
    #{type => ~"button", id => Id, 'data-zev-choice' => Value}.

-doc """
After a successful write, return a 303 redirect to `Location` without
calling `Render`. For requests with `zev-form: save`, call `Render()` and
return its HTML with status 200 and `zev-form: saved`.

Render the form from the exact write result. A subsequent GET might already
show somebody else's revision. The request header only selects presentation.
""".
-spec saved(zev_http:context(), binary(), fun(() -> iodata())) -> zev_http:response().
saved(#{request := #{headers := #{~"zev-form" := ~"save"}}}, _, Render) ->
    zev_http:header(~"zev-form", ~"saved", zev_http:html(Render()));
saved(_, Location, _) -> zev_http:redirect(Location).
