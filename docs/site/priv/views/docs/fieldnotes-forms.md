Remember a display name with a normal HTML form. A blank name shows an error beside the input. A valid name redirects to the saved form. Continue in the same `fieldnotes/` app after [A live greeting](/docs/fieldnotes-live), with the server stopped.

## Add the page and its routes {#page}

Generate the preferences page from `fieldnotes/`.

@snippet fieldnotes_forms_generate "Terminal · fieldnotes/" terminal

Replace `src/fieldnotes.erl` with the complete module below. It keeps every earlier route, the live client and the layout. GET displays the preferences form. POST processes a submission.

@snippet fieldnotes_forms_app "src/fieldnotes.erl"

Live setup already installed sessions and CSRF. Both preferences routes use `zev:browser()` so the form receives a session token and submissions are checked before your page runs.

## Validate and redisplay input {#validation}

Replace the generated page and template with the two files below.

@snippet form_page "src/fieldnotes_preferences_page.erl"

@snippet form_template "priv/views/preferences.mustache"

In `fields/0`, `{~"name", display_name, text}` connects the HTML input named `name` to the Erlang field `display_name`. `zev_form:cast/2` reads it as text. The page trims whitespace and checks for 1–80 characters. Undeclared fields never become attributes.

An invalid submission renders again with status 422. `zev_form:data/2` supplies the entered values and errors, so the visitor can correct the field. Save nothing while errors remain. On success, the response stores the name in this browser's session and redirects with 303. Refreshing the resulting GET leaves the saved name unchanged.

Keep the hidden `csrf` input. It is protection against another site causing a browser to submit unwanted changes, and the middleware rejects a missing or wrong token.

Replace the generated test to cover both successful and rejected submissions.

@snippet form_tests "test/fieldnotes_preferences_page_tests.erl"

The test deliberately sends missing tokens, malformed text, blank and overlong names, then checks that a valid name is escaped and remembered. Its explicit local origin keeps the test independent of your development port.

## Check an invalid form {#check}

Run `bin/zev test`, then `bin/zev server --port 4000`. Open [preferences](http://127.0.0.1:4000/preferences). Leave the name empty and press **Save name**. Expect “Enter a name of 1-80 characters.” beside the input. Enter `Ada`, save and reload. The input should still contain `Ada`.

The earlier live greeting still starts with its own empty name. Live state and a browser preference have different lifetimes. [Remember a visitor](/docs/fieldnotes-sessions) will connect the form to a JSON client and explain those limits.

Stop with `q().` and continue with [Saved members and books](/docs/fieldnotes-records). [Forms](/docs/forms) explains full versus partial submissions, parser limits and the validation boundary.
