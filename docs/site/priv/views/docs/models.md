A model is an Erlang module that describes a table. It can also express rules that matter to the application. For example, a parcel can weigh zero but cannot have a negative weight.

## Add it {#add}

For this example, run `zev new shipping` in your projects folder, then `cd shipping` and `bin/zev generate model parcel weight:integer`. The generator adds `zev_store`, a model and a test. A model can validate a draft without opening a database.

In the generated `src/shipping_parcel.erl`, export `validate/1` alongside `schema/0` and add this function.

@snippet model_shared_validation "src/shipping_parcel.erl"

## Use it {#use}

From `shipping/`, run `bin/zev server` and try these expressions at the Erlang prompt.

@snippet database_reference_10 "Erlang prompt · shipping"

Expect both matches to succeed. A weight of `-1` reaches your rule and fails with `nonnegative`. The text `~"heavy"` fails the earlier type check with `invalid_type`. `validate/1` receives the complete set of proposed field values, including defaults and unchanged fields. Return an empty map to accept them or a map of fields to error atoms. The store checks again when saving.

A model can also own a named operation. In this separate example, a member can be renamed only if the current revision matches the one the editor saw.

@snippet model_rules "src/recordnotes_members.erl · validation and rename"

### Use one form for new and saved records {#record-form}

In the [private ledger example](/docs/records#scope), each category needs a name and an owner. The person filling out the form can change only the name.

For a new category, `Category = zev_store:new(Store, category)` builds a map with model defaults and the signed-in owner's ID. It needs no query and has no ID or revision of its own. For editing, use the row from `{ok, Category} = zev_store:get(Store, category, Id)`. Bind either map with `zev_model_form:bind(Category, [name], #{})` to display its `values`.

On POST, pass the parsed fields to `create/2` or `edit/3`. Binding reads only the fields you list. Missing fields keep their defaults or original values. Keep the owner off both forms and include a hidden `revision` field on the edit form. Erlang matches that submitted `Revision` against the freshly loaded row before binding.

@snippet record_scope_form "src/ledger.erl · form submissions"

For `{invalid, Values, Errors}`, redisplay those values and errors with the original revision. `zev_store:save/2` checks the input again and returns `{ok, Saved}` on success. The write checks ownership and, for edits, the revision. If two tabs save the same revision, the second gets `{error, conflict}`. Keep the draft while the editor reviews the latest row.

## Limits {#limits}

Keep validation pure. Use a database constraint such as `unique => true` for a rule that two concurrent writers could otherwise violate. A required text field accepts an empty binary. Check for blank names explicitly if your application needs one.

A relationship stores an integer foreign key. Use `include` in a query or call `zev_store:load/3` to fetch the related rows. Until you do, the relationship key is absent. Loading an empty relationship returns `null` for one row or `[]` for a collection.

## Go further {#next}

[Records](/docs/records) covers queries and revisions. [Fieldnotes](/docs/fieldnotes-records) adds routes and forms to a generated model.
