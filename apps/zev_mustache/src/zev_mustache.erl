-module(zev_mustache).
-moduledoc """
Mustache rendering from a loaded template snapshot.

`discover/1` loads visible `.mustache` files; `load/2` selects an allowlist.
Register the resulting map with `zev_view`. Loading parses templates/partials;
rendering performs no filesystem lookup. Names are root-relative without extension.

Bindings expose `data`, `state`, `params`, and `assets`. All variable syntax,
including triple braces/ampersands, escapes ordinary values for HTML. Use
rendered content and live components only in body positions. Partials retain
Mustache section context. Application lambdas are rejected. The built-in
`asset` section resolves a literal `Ctx.assets.urls` alias and escapes its URL.
""".
-compile(warn_missing_doc).
-behaviour(zev_renderer).
-export([prepare/2, discover/1, load/2, templates/1, render/3, with_assets/2]).

%% Explicitly loaded registrations remain fixed allowlists.
-doc """
Preserves `Options` unchanged when `templates` exists, retaining its allowlist.
Otherwise merges `discover(Directory)` into `Options`, supplying parsed templates.
Requests never select/load files.
""".
prepare(_Directory, #{templates := _} = Options) -> Options;
prepare(Directory, Options) -> maps:merge(Options, discover(Directory)).

%% The bundle prepares the template and asset snapshots together. Retain
%% the original so middleware can still replace assets on a single request.
-doc false.
with_assets(Options, Assets) ->
    Options#{asset_binding => {Assets, normalize(Assets)}}.

-doc """
Loads visible `.mustache` files recursively through `zev_files:scan/1`, excluding
hidden entries/descendant symlinks. Missing directories yield empty template maps.
Returns the prepared map from `load/2`, with the same loading errors.
""".
discover(Directory) ->
    Names = [binary:part(Name, 0, byte_size(Name) - 9) ||
        {Name, _} <- zev_files:scan(Directory), filename:extension(Name) =:= <<".mustache">>],
    load(Directory, Names).

%% Load a fixed template allowlist at startup. Requests never select files.
-doc """
Loads binary names as a fixed template/partial allowlist, returning
`#{templates => ParsedTemplates}`.

Names omit the extension and use slash-separated ASCII letters, digits,
underscores, or hyphens. Reads `Name.mustache` beneath trusted `Directory`.
Partials resolve from that root and must appear in the allowlist.

Errors: `{invalid_template_name, Name}`, `{badmatch, {error, FileReason}}`,
`{file_not_found, PartialName, enoent}` for missing partials, and
`{incorrect_format, Reason}` for `bbmustache` syntax errors during parsing.
""".
load(Directory, Names) ->
    Sources = maps:from_list([{Name, read_template(Directory, Name)} || Name <- Names]),
    Reader = fun(_, Name) ->
        case maps:find(iolist_to_binary(Name), Sources) of
            {ok, Source} -> {ok, Source};
            error -> {error, enoent}
        end
    end,
    #{templates => maps:map(fun(_, Source) ->
        bbmustache:parse_binary(Source, [raise_on_partial_miss, {partial_file_reader, Reader}])
    end, Sources)}.

-doc """
Returns the loaded binary template names, in unspecified order.
""".
templates(#{templates := Templates}) -> maps:keys(Templates).

-doc """
Renders a loaded template to HTML byte iodata using the map from `load/2`, `discover/1`,
or `prepare/2`. Atom binding keys become binaries; input text never creates atoms.
Tagged `content`/`head` slots insert rendered HTML. Built-in `asset` trims its
literal body and looks up the alias in `Ctx.assets.urls`.

With component middleware, `{{{live}}}` renders the only declared component.
Use `{{{live.date}}}` for a component named `date`. Only slots used in the
template render. Each inserts trusted HTML and should appear once. Load the
live script once in the document. Template data cannot register callbacks.

Errors: `{unknown_template, Name}`, `template_lambdas_not_supported` for functions
in ordinary bindings, `expected_rendered_content` for invalid content/head slots,
`{unknown_asset, Alias}`. Ordinary values are escaped even in triple braces;
this does not sanitize URLs, scripts, or CSS.
""".
render(Name, Ctx, #{templates := Templates} = Options) ->
    Template = case maps:find(Name, Templates) of
        {ok, Loaded} -> Loaded;
        error -> error({unknown_template, Name})
    end,
    Bindings0 = bindings(Ctx, Options),
    Bindings1 = lists:foldl(fun(Key, Acc) ->
        case maps:find(Key, Ctx) of
            {ok, Content} ->
                _ = zev_view:content(Content),
                Acc#{atom_to_binary(Key) => Content};
            error -> Acc
        end
    end, Bindings0, [content, head]),
    %% This one built-in section only looks up a literal name in the snapshot.
    %% Application lambdas remain forbidden; the result is escaped exactly once.
    Urls = maps:get(urls, maps:get(assets, Ctx, #{}), #{}),
    Asset = fun(Name0, _Render) ->
        AssetName = string:trim(iolist_to_binary(Name0)),
        case maps:find(AssetName, Urls) of
            {ok, Url} -> zev_view:escape(Url);
            error -> error({unknown_asset, AssetName})
        end
    end,
    {Bindings, Serialize} = live_slots(Ctx, Bindings1#{~"asset" => Asset}),
    bbmustache:compile(Template, Bindings, [{key_type, binary},
        {value_serializer, Serialize}, {escape_fun, fun(Value) -> Value end}]).

bindings(#{assets := Assets} = Ctx, #{asset_binding := {Assets, Binding}}) ->
    (normalize(maps:with([data, state, params], Ctx)))#{~"assets" => Binding};
bindings(Ctx, _) ->
    normalize(maps:with([data, state, params, assets], Ctx)).

%% A fresh key distinguishes middleware slots from ordinary template values.
%% The renderer runs on insertion, never while preparing unused bindings.
live_slots(#{zev_live := Slots} = Ctx, Bindings) ->
    Key = make_ref(),
    Named = maps:map(fun(_, Render) -> #{Key => Render} end, Slots),
    Default = case maps:values(Slots) of
        [Only] -> Only;
        _ -> fun(_) -> error(live_component_id_required) end
    end,
    Serialize = fun
        (#{Key := Render}) -> iolist_to_binary(Render(Ctx));
        (Value) -> serialize(Value)
    end,
    {Bindings#{~"live" => Named#{Key => Default}}, Serialize};
live_slots(_, Bindings) -> {Bindings, fun serialize/1}.

%% Escape at insertion, keeping booleans and collections intact for sections.
%% All variable syntaxes share this rule, including triple braces and ampersands.
serialize({zev_html, _} = Content) -> iolist_to_binary(zev_view:content(Content));
serialize(Value) ->
    zev_view:escape(unicode:characters_to_binary(bbmustache:default_value_serializer(Value))).

read_template(Directory, Name) ->
    case re:run(Name, <<"^[a-zA-Z0-9_-]+(/[a-zA-Z0-9_-]+)*$">>, [{capture, none}]) of
        match -> ok;
        nomatch -> error({invalid_template_name, Name})
    end,
    {ok, Source} = file:read_file(filename:join(Directory, binary_to_list(<<Name/binary, ".mustache">>))),
    Source.

%% Convert developer-owned keys, never create atoms from template/input text.
normalize(Map) when is_map(Map) ->
    maps:from_list([{key(K), normalize(V)} || {K, V} <- maps:to_list(Map)]);
normalize(List) when is_list(List) -> [normalize(V) || V <- List];
%% bbmustache also looks up binary keys inside property lists.
normalize({Key, Value}) when is_binary(Key) -> {Key, normalize(Value)};
%% Section lambdas bypass bbmustache's value serializer.
normalize(Fun) when is_function(Fun) -> error(template_lambdas_not_supported);
normalize(Value) -> Value.

key(Key) when is_atom(Key) -> atom_to_binary(Key);
key(Key) when is_binary(Key) -> Key.
