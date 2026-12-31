# Browser forms and access

For ordinary cookie-backed forms in a supported generated app, preview
`zev add sessions --dry-run`, then use `zev add sessions` and `bin/zev build`.
With an older pinned CLI or custom setup, add matching `zev_session` and
`zev_csrf` dependencies and OTP applications manually. In `APP:config/0`, configure `sessions` with
`store` and the exact `origin`. `development_http => true` is for local HTTP;
production uses HTTPS. Inspect the `zev_session:options/0` type and
`zev:browser/1` function with [targeted help](api-help.md).

Since 0.7.0, setup generates `origin => development`. With the CLI and libraries
on the same release tag, `zev server` derives the exact loopback listener origin,
including port 0; an explicit `APP_ORIGIN` wins. Packaged startup needs an
explicit origin. Preserve existing binary origins. For socket-free tests of
this mode, use `zev_test:with_app/3`; public-page `zev:compile/2` tests can disable
sessions explicitly. Read `zev:config/2` for the complete mode contract.

Apply `[zev:browser()]` to both GET form and POST action routes. Include the
hidden `csrf` field from `Ctx.state.csrf`, or send `X-CSRF-Token`; preserve origin
checks. Keep GET/HEAD/OPTIONS free of business writes. Ordinary URL-encoded
browser submissions arrive parsed in `Ctx.state.form`. On a supporting revision,
`zev_form:cast(Declaration, Fields)` accepts trusted `{WireBinary, AttributeAtom,
Type}` triples and returns a form with converted `attributes`, original `values`,
and `errors`. Persist only with `errors =:= []`, keeping model/business validation
and ownership explicit. Attach backend validation issues to `Form.errors` for
redisplay. Outside that pipeline, `zev_http:form/1` and `query/1` return tagged
results/errors that callers must handle. Do not treat absent checkboxes as true.

For related routes on a supporting revision, use
`zev_web:group([zev:browser(), Auth], Routes)` to share browser/auth checks;
route-local store assignment runs afterward. Put public routes outside the
group. An explicit `zev_view:page(Module, Action)` selects an exported action
without path dispatch; preserve ownership checks inside each action.

Use `zev_form:values(Declaration, Attributes)` for initial/edit values and
`zev_form:data(Declaration, Form)` for safe template values, field errors, and
`selected.Wire.true/false/unset/invalid` flags. Keep the submitted form for 422
and 409; do not reconstruct rejected input from converted attributes. Render an
invalid select option explicitly. Full casting treats missing fields as blank;
`#{partial => true}` omits missing fields. Before partial-edit redisplay, overlay
submitted `values` on `zev_form:values(Declaration, StoredAttributes)` values;
retain the partial form's attributes/errors. Otherwise absent boolean controls
show new-form defaults instead of stored values. Raw values can contain invalid UTF-8
or nonbinary terms; only `data/2` prepares them for display. Templates still
escape text. Read the installed `zev_form` native help for types and errors.

Return `{render, Data, #{status => 422}}` for validation errors, preserving safe
submitted values. Use a 303 redirect after success. Session changes wrap the
returned response/render result: `zev_session:put/3`, `renew/2`, or `clear/1`.
Session data alone establishes neither identity nor record authorization.
Renew after verified login; check record ownership atomically with writes.

Mustache escapes ordinary values, including triple braces. Only tagged rendered
content bypasses escaping. Validate URL schemes separately; keep untrusted text
out of scripts. Memory sessions disappear on restart; durable sessions require
explicit storage setup.

## Optional feedback

If installed help includes `zev_enhance:assets/0`, keep the native POST.
Use `data-zev-check` for a separate read-only validation path. For inline
Save use `data-zev-submit="inline"` and `zev_enhance:saved/3` with the row
returned by the write. Pair the draft with its original hidden revision
(`data-zev-revision`) through conflicts and reconnects. Never retry an
uncertain write automatically. See `docs/site/priv/views/docs/forms.md`.

## Canonical example and checks

At the project's framework revision, read `docs/site/priv/views/docs/forms.md` and the
needed `docs/site/priv/docs/snippets/form_*.txt` files:
`form_dependencies`, `form_app`, `form_page`, `form_template`, `form_tests`.
They implement saved display-name preferences. `sessions.md` covers the
session lifecycle; `auth.md` and `private-todos.md` cover verified identity and
private records.

Test a first GET, same-cookie POST with valid origin/token, rejected missing or
wrong token/origin, 422 validation, 303 success, and escaped redisplay. For private
records, also test anonymous and other-owner denial. `zev:compile/2` tests need
explicitly started session dependencies/store; stop the owned store afterward.

On a supporting revision, `zev_test` is included in `zev` with no extra
dependency. `zev_test:with_app(App, Overrides, Fun)` compiles without a listener,
owns a fresh memory session store, and cleans it up after the callback. Start
dependencies explicitly. Use `zev_store:temporary(AppDb:models(), Fun)` for
a fresh in-memory SQLite store in each test. Seed it in the callback and
finish any spawned work before returning. Generated resource journeys test their route
contribution, not application registration or authorization; add a full app
journey for access policy. `with_app/3` starts no application child workers and refuses
an inherited custom session store unless the test overrides it explicitly.
For an already compiled handler, `zev_test:new(Handler, Origin)` starts nothing.
Pass each `{Response, NextClient}` forward to retain that client's cookies.
`form(Response, Action)` captures the exact form's hidden fields; `submit/3`
merges explicit editable values and sends one URL-encoded request. Keep the
original form for stale-revision assertions. Use raw `request/4` for missing
tokens, wrong origins, and malformed bodies; it adds no protection fields.
Inspect the original status before explicitly following a redirect with
`follow/3` and a small limit. These application journeys complement real browser
and HTTP checks; they do not simulate browser controls or cookie expiry.
