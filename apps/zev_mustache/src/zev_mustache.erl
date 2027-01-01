-module(zev_mustache).
-moduledoc """
Mustache rendering from a loaded template snapshot.

`discover/1` loads visible `.mustache` files; `load/2` selects an allowlist.
Register the resulting map with `zev_view`. Loading parses templates/partials;
rendering performs no filesystem lookup. Names are root-relative without extension.

Bindings expose `data`, `state`, `params`, and `assets`. All variable syntax,
including triple braces/ampersands, escapes ordinary values for HTML. Use
rendered content and live components only in body positions. Partials retain
Mustache section context. The built-in `asset` section resolves a literal
`Ctx.assets.urls` alias and escapes its URL. Both assets and live slots
are optional context data. Standalone callers can omit them. The bundle
supplies URL mappings and Live supplies `Ctx.zev_live`, a map of trusted
render functions. Never populate these slots from submitted data.

Rendering skips map entries whose keys appear nowhere in the template or its
partials. A tag that selects a function as its value, or shows text that is
not valid UTF-8, raises an error naming the path to it. See `render/3`.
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
-spec prepare(file:filename_all(), map()) -> map().
prepare(_Directory, #{templates := _} = Options) -> Options;
prepare(Directory, Options) -> maps:merge(Options, discover(Directory)).

%% The bundle prepares the template and asset snapshots together. Retain
%% the original so middleware can still replace assets on a single request.
-doc false.
with_assets(Options, Assets) ->
    Options#{asset_binding => {Assets, normalize(Assets, all, [assets])}}.

-doc """
Loads visible `.mustache` files recursively through `zev_files:scan/1`, excluding
hidden entries/descendant symlinks. Missing directories yield empty template maps.
Returns the prepared map from `load/2`, with the same loading errors.
""".
-spec discover(file:filename_all()) -> #{templates := map()}.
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

Errors name the template as given, without its extension:

- `{invalid_template_name, Name}` for a name outside that form.
- `{template_file, Name, FileReason}` when the file cannot be read, such as
  `enoent` for a missing file or `eacces` for one without read permission.
- `{invalid_template, Name, Reason}` for a mistake in that file's own text,
  even when another template includes it as a partial. `Reason` is
  `{unclosed_section, Tag}` for a `{{#Tag}}` or `{{^Tag}}` with no `{{/Tag}}`,
  `{unexpected_section_end, Tag}` for a `{{/Tag}}` that closes nothing open at
  that point, `unclosed_tag` for a tag missing its closing braces,
  `invalid_delimiters` for a malformed `{{=...=}}` tag, or
  `{missing_partial, Partial}` when `{{> Partial}}` names a template outside the
  allowlist. `Tag` and `Partial` are binaries as written in the file.
""".
-spec load(file:filename_all(), [binary()]) -> #{templates := map()}.
load(Directory, Names) ->
    Sources = maps:from_list([{Name, read_template(Directory, Name)} || Name <- Names]),
    %% bbmustache parses a partial again inside each template that includes it,
    %% and reports its mistakes there. Checking every file alone first names
    %% the file to open, in the same order on every run.
    lists:foreach(fun(Name) -> check(Name, Sources) end, lists:sort(maps:keys(Sources))),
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
-spec templates(#{templates := map(), _ => _}) -> [binary()].
templates(#{templates := Templates}) -> maps:keys(Templates).

-doc """
Renders a loaded template to HTML byte iodata using the map from `load/2`, `discover/1`,
or `prepare/2`. Tagged `content`/`head` slots insert rendered HTML. Built-in `asset`
trims its literal body and looks up the alias in `Ctx.assets.urls`.

The renderer collects names across the template and all its partials. It
walks lists under matching keys even when the name occurs on another path.
A name matches a key that is a binary, a string, an atom, or an integer
written in decimal, so `{{state.cart.1}}` reads key `1`. When several keys
share a name the binary wins, then the string, the atom, and the integer. Keys
of other types, such as tuples, cannot be named. Input text never creates atoms.

A `#` section is skipped, and a `^` section shown, when its value is missing,
`false`, `undefined`, `null`, `nil`, an empty list, or an empty binary. Every
other value opens the `#` section, including `0` and an empty map. As a
variable `undefined`, `null`, and `nil` insert nothing; `false` inserts `false`.

With component middleware, `{{{live}}}` renders the only declared component.
Use `{{{live.date}}}` for a component named `date`. Only slots used in the
template render. Each inserts trusted HTML and should appear once. Load the
live script once in the document. Template data cannot register callbacks.

Errors: `{unknown_template, Name}`, `expected_rendered_content` for invalid
content/head slots, `{unknown_asset, Alias}`. A variable, section, or inverted
section selecting a function raises `{template_lambdas_not_supported, Path}`.
Selecting an improper list raises `{unsupported_template_value, Path}`.
A lookup through a function for a nested field treats that field as missing.
Inserting a whole map as text raises `unsupported_term`. A tuple such as a date
counts as present in a section. Printing it raises
`{unsupported_template_value, Path}`. Format dates in the handler first.
A variable showing a binary or string that is not valid UTF-8 raises
`{template_value_not_utf8, Path}`. The error never includes the bytes.
`Path` lists the keys and 1-based list positions leading to the value, such as
`[state, clock]` or `[data, items, 2, price]`. When several values a tag can
name hold the same invalid bytes, `Path` leads to one of them. Unused
functions, improper lists, and invalid text do not raise these errors, and a
section may test invalid text without showing it. Ordinary values are escaped
even in triple braces; this does not sanitize URLs, scripts, or CSS.
""".
-spec render(binary(), map(), #{templates := map(), _ => _}) -> iodata().
render(Name, Ctx, #{templates := Templates} = Options) ->
    Template = case maps:find(Name, Templates) of
        {ok, Loaded} -> Loaded;
        error -> error({unknown_template, Name})
    end,
    {Guarded, Names} = inspect(Template),
    Bindings0 = bindings(Ctx, Options, Names),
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
    %% The guard before an inverted section calls it too, and renders nothing.
    Urls = maps:get(urls, maps:get(assets, Ctx, #{}), #{}),
    Asset = fun
        (guard, _Render) -> ~"";
        (Name0, _Render) ->
            AssetName = string:trim(iolist_to_binary(Name0)),
            case maps:find(AssetName, Urls) of
                {ok, Url} -> zev_view:escape(Url);
                error -> error({unknown_asset, AssetName})
            end
    end,
    %% Only a value that cannot be shown pays for finding where it came from.
    Where = fun(Value) -> where(Value, maps:with([data, state, params, assets], Ctx), Names) end,
    {Bindings, Serialize} = live_slots(Ctx, Bindings1#{~"asset" => Asset}, Where),
    bbmustache:compile(Guarded, Bindings, [{key_type, binary},
        {value_serializer, Serialize}, {escape_fun, fun(Value) -> Value end}]).

bindings(#{assets := Assets} = Ctx, #{asset_binding := {Assets, Binding}}, Names) ->
    (normalize(maps:with([data, state, params], Ctx), Names, []))#{~"assets" => Binding};
bindings(Ctx, _, Names) ->
    normalize(maps:with([data, state, params, assets], Ctx), Names, []).

%% Returns the template with guarded inverted sections, and every name its
%% tags use. bbmustache has neither an accessor for parsed tags nor a hook for
%% lookups, so this reads its 1.12.2 record: {bbmustache, Tags, Partials, ...}.
%% A partial is {Name, Tags}, or a bare name when its file was missing.
inspect(Template) ->
    Tags = element(2, Template),
    Partials = element(3, Template),
    Names = lists:foldl(fun names/2, [], [Tags | [Loaded || {_, Loaded} <- Partials]]),
    Guard = fun({Name, Loaded}) -> {Name, guard(Loaded)}; (Missing) -> Missing end,
    {setelement(3, setelement(2, Template, guard(Tags)), lists:map(Guard, Partials)),
        maps:from_keys(Names, [])}.

%% Each lookup uses one dot-separated part of a tag, in whichever section
%% context is current. Names are therefore collected for the whole template.
names([{'#', Keys, Tags, _Source} | Rest], Names) -> names(Rest, names(Tags, Keys ++ Names));
names([{'^', Keys, Tags} | Rest], Names) -> names(Rest, names(Tags, Keys ++ Names));
names([{_Variable, Keys} | Rest], Names) -> names(Rest, Keys ++ Names);
names([_TextOrPartial | Rest], Names) -> names(Rest, Names);
names([], Names) -> Names.

%% bbmustache skips an inverted section for any truthy value, with no hook.
%% An empty section on the same name goes first: it renders nothing, and
%% bbmustache calls a rejected value there as it would a section lambda.
guard([{'^', Keys, Tags} | Rest]) ->
    [{'#', Keys, [], guard}, {'^', Keys, guard(Tags)} | guard(Rest)];
guard([{'#', Keys, Tags, Source} | Rest]) -> [{'#', Keys, guard(Tags), Source} | guard(Rest)];
guard([Tag | Rest]) -> [Tag | guard(Rest)];
guard([]) -> [].

%% A fresh key distinguishes middleware slots from ordinary template values.
%% The renderer runs on insertion, never while preparing unused bindings.
live_slots(#{zev_live := Slots} = Ctx, Bindings, Where) ->
    Key = make_ref(),
    Named = maps:map(fun(_, Render) -> #{Key => Render} end, Slots),
    Default = case maps:values(Slots) of
        [Only] -> Only;
        _ -> fun(_) -> error(live_component_id_required) end
    end,
    Serialize = fun
        (#{Key := Render}) -> iolist_to_binary(Render(Ctx));
        (Value) -> serialize(Value, Where)
    end,
    {Bindings#{~"live" => Named#{Key => Default}}, Serialize};
live_slots(_, Bindings, Where) -> {Bindings, fun(Value) -> serialize(Value, Where) end}.

%% Escape at insertion, keeping booleans and collections intact for sections.
%% All variable syntaxes share this rule, including triple braces and ampersands.
serialize({zev_html, _} = Content, _) -> iolist_to_binary(zev_view:content(Content));
%% A variable tag reached a rejected value: raise its error.
serialize(Reject, _) when is_function(Reject, 2) -> Reject(~"", none);
serialize(Value, Where) when is_tuple(Value) ->
    error({unsupported_template_value, Where(Value)});
serialize(Value, Where) ->
    case unicode:characters_to_binary(bbmustache:default_value_serializer(Value)) of
        Text when is_binary(Text) -> zev_view:escape(Text);
        %% Invalid or cut-off UTF-8. Say where the value is, never what it holds.
        _ -> error({template_value_not_utf8, Where(Value)})
    end.

%% Values carry no path, and checking each one while preparing bindings would
%% charge pages that never show it. A failed render instead retraces
%% normalize/3 through the entries a tag can name, looking for the value. When
%% the same bytes sit at several such paths, the first one found is reported.
where(Value, Read, Names) ->
    case locate(Value, Read, Names, []) of
        [Path | _] -> Path;
        [] -> []
    end.

locate(Value, Value, _, Path) -> [lists:reverse(Path)];
locate(Value, Map, Names, Path) when is_map(Map) ->
    [Found || {_, Key, Entry} <- entries(Map, Names),
        Found <- locate(Value, Entry, Names, [Key | Path])];
locate(Value, List, Names, Path) when length(List) >= 0 ->
    [Found || {Index, Item} <- lists:enumerate(List),
        Found <- locate(Value, Item, Names, [Index | Path])];
locate(Value, {Key, Entry}, Names, Path) when is_binary(Key) ->
    locate(Value, Entry, Names, [Key | Path]);
locate(_, _, _, _) -> [].

read_template(Directory, Name) ->
    case re:run(Name, ~B"^[a-zA-Z0-9_-]+(/[a-zA-Z0-9_-]+)*\z", [{capture, none}]) of
        match -> ok;
        nomatch -> error({invalid_template_name, Name})
    end,
    case file:read_file(filename:join(Directory, binary_to_list(<<Name/binary, ".mustache">>))) of
        {ok, Source} -> Source;
        {error, Reason} -> error({template_file, Name, Reason})
    end.

%% Without a partial reader bbmustache lists the partials a file includes
%% instead of loading them: see inspect/1 for the record this reads.
check(Name, Sources) ->
    Unread = fun(_, _) -> {error, enoent} end,
    Partials = try bbmustache:parse_binary(map_get(Name, Sources), [{partial_file_reader, Unread}]) of
        Parsed -> element(3, Parsed)
    catch error:{incorrect_format, Reason} -> error({invalid_template, Name, syntax(Reason)})
    end,
    case [Partial || Partial <- Partials, not is_map_key(Partial, Sources)] of
        [] -> ok;
        Missing -> error({invalid_template, Name, {missing_partial, lists:min(Missing)}})
    end.

%% Callers match this module's documented reasons, not bbmustache's. Its
%% remaining reasons in 1.12.2 all concern a set-delimiter tag.
syntax({section_end_tag_not_found, <<"/", Tag/binary>>}) -> {unclosed_section, Tag};
syntax({section_is_incorrect, Tag}) -> {unexpected_section_end, Tag};
syntax(unclosed_tag) -> unclosed_tag;
syntax(_) -> invalid_delimiters.

%% Convert developer-owned keys, never create atoms from template/input text.
%% Only entries a tag can name are kept and visited: lookups go by name, so
%% the rest cannot change the result however large or unusual they are.
normalize(Map, Names, Path) when is_map(Map) ->
    Entries = entries(Map, Names),
    case fields(Entries, Names, Path) of
        Fields when map_size(Fields) =:= length(Entries) -> Fields;
        %% Keys of different types shared a name: let named/2 choose between them.
        Shared -> fields(named(maps:keys(Shared), Map), Names, Path)
    end;
%% length/1 fails in a guard for an improper list, leaving it to a later clause.
normalize(List, Names, Path) when length(List) >= 0 -> items(List, 1, Names, Path);
%% bbmustache also looks up binary keys inside property lists.
normalize({Key, Value}, Names, Path) when is_binary(Key) ->
    {Key, normalize(Value, Names, [Key | Path])};
normalize(Fun, _, Path) when is_function(Fun) -> reject(template_lambdas_not_supported, Path);
normalize(Improper, _, Path) when is_list(Improper) -> reject(unsupported_template_value, Path);
%% Erlang code says `undefined` for a value that is absent, as maps:get/3 and
%% proplists:get_value/2 callers do. bbmustache knows only `null` and `nil`.
normalize(undefined, _, _) -> null;
normalize(Value, _, _) -> Value.

fields(Entries, Names, Path) ->
    maps:from_list([{Name, normalize(Value, Names, [Key | Path])} || {Name, Key, Value} <- Entries]).

items([Value | Rest], Index, Names, Path) ->
    [normalize(Value, Names, [Index | Path]) | items(Rest, Index + 1, Names, Path)];
items([], _, _, _) -> [].

%% Fail where a template reads the value, not while preparing bindings: a
%% page that never names it still renders. bbmustache calls a two-argument
%% function for a section, and serialize/1 does for a variable. The path lists
%% the keys and list positions leading to the value, as the developer wrote them.
reject(Reason, Path) ->
    Where = lists:reverse(Path),
    fun(_Source, _Render) -> error({Reason, Where}) end.

%% A tag names a binary key by its text, and likewise a string, an atom, or
%% an integer written in decimal. Keys of other types cannot be named and are
%% left out.
%%
%% Visit whichever is smaller, the map or the template's names, so a large
%% map costs no more than the names that could address it.
entries(Map, Names) when is_map(Names), map_size(Names) < map_size(Map) ->
    named(maps:keys(Names), Map);
entries(Map, Names) ->
    [{Name, Key, Value} || Key := Value <- Map, Name <- name(Key),
        Names =:= all orelse is_map_key(Name, Names)].

name(Key) when is_binary(Key) -> [Key];
name(Key) when is_atom(Key) -> [atom_to_binary(Key)];
name(Key) when is_integer(Key) -> [integer_to_binary(Key)];
name(Key) when is_list(Key) -> [unicode:characters_to_binary(Key) || io_lib:char_list(Key)];
name(_) -> [].

%% When keys of different types share a name, the binary wins, then the
%% string, the atom, and the integer: the order never depends on map layout.
named(Names, Map) ->
    [{Name, Key, map_get(Key, Map)} || Name <- Names,
        Key <- lists:sublist([Form || Form <- keys(Name), is_map_key(Form, Map)], 1)].

keys(Name) ->
    String = case unicode:characters_to_list(Name) of
        Text when is_list(Text) -> [Text];
        _ -> []
    end,
    Atom = try [binary_to_existing_atom(Name)] catch error:badarg -> [] end,
    Integer = try binary_to_integer(Name) of
        Decimal -> [Decimal || integer_to_binary(Decimal) =:= Name]
    catch error:badarg -> []
    end,
    [Name] ++ String ++ Atom ++ Integer.
