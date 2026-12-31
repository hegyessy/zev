-module(zev_model_form).
-moduledoc """
Turn text fields into an ordinary change preview. Choose the model or
saved original and the editable fields in application code. Keep the
original on the server or fetch it on submission and match its revision
against the one shown to the user before binding.
""".
-compile(warn_missing_doc).
-export([bind/3]).

-doc """
Bind flat, binary-keyed form parameters to a model, `zev_store:new/2` map or saved row.

    Form = zev_model_form:bind(Book, [title, published], Params),
    #{values := Values, errors := Errors} = Form.

Use `Values` to display the editable fields, escaping them for the output
context. Invalid dates keep their input text. On submission pass `Form`
to `zev_store:save/2`. Never accept a complete preview from a client.

Only listed fields are read. Omission retains the original or the model
default. Text preserves whitespace and empty strings. For other types
an empty field submits `null`. Use decimal integers (up to 20 characters,
including a sign), `true` or `false`, dates like `2024-02-29` and UTC timestamps like `2024-02-29T09:00:00Z`.
Submit an explicit `false` to clear a checkbox. A malformed value fails
type validation. Extra parameters are ignored.
""".
-spec bind(module() | zev_model:unsaved() | zev_model:row(), [atom()], map()) -> zev_model:change().
bind(Source, Allowed, Params) when is_map(Params) ->
    Model = case Source of
        #{'__meta__' := #{model := M}} -> M;
        M when is_atom(M) -> M
    end,
    #{fields := Fields} = Spec = zev_model:normalize(Model),
    Bind = fun(K, {Input, Values}) ->
        Field = maps:get(K, Fields),
        case maps:find(atom_to_binary(K), Params) of
            error -> {Input, Values#{K => initial(Source, K, Field)}};
            {ok, Raw} ->
                Text = case zev_model:valid(text, Raw) of true -> Raw; false -> <<>> end,
                {Input#{K => parse(Field, Raw)}, Values#{K => Text}}
        end
    end,
    {Submitted, Display} = lists:foldl(Bind, {#{}, #{}}, Allowed),
    (zev_model:prepare(Spec, Source, Submitted))#{values => Display}.

initial(Source, K, _) when is_map(Source) -> format(maps:get(K, Source));
initial(_, _, Field) -> format(maps:get(default, Field, null)).

format(null) -> <<>>;
format(V) when is_binary(V) -> V;
format(V) when is_integer(V) -> integer_to_binary(V);
format(V) when is_boolean(V) -> atom_to_binary(V);
format(V) -> zev_iso8601:format(V).

%% Leave unparseable text in the submission so save/2 independently
%% rejects it even if the caller discards the preview's errors.
parse(_, V) when not is_binary(V) -> invalid;
parse(#{type := text}, Text) -> Text;
parse(_, <<>>) -> null;
parse(#{type := integer}, Text) when byte_size(Text) =< 20 ->
    try binary_to_integer(Text) catch error:badarg -> Text end;
parse(#{type := boolean}, ~"true") -> true;
parse(#{type := boolean}, ~"false") -> false;
parse(#{type := Type}, Text) when Type =:= date; Type =:= timestamp ->
    case zev_iso8601:parse(Type, Text) of
        {ok, Value} -> Value;
        error -> Text
    end;
parse(_, Text) -> Text.
