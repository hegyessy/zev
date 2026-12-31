-module(zev_live_rows).
-moduledoc """
Render an ordered list of keyed rows with an explicit, replaceable cache.
No process, application startup, template engine or transport is required.
For automatic cache management inside a Live component see `zev_live:rows/3`.

Pass the previous cache only within the same authorized view. Drop it when
the audience or display policy changes. A renderer must be a pure function
of its input. Include every value that affects the result, including
permissions and formatting. Render trusted UTF-8 HTML and escape user text.

```erlang
Draw = fun(N) -> [~"<li>", integer_to_binary(N), ~"</li>"] end,
{_, Cache} = zev_live_rows:render([{a, 2}, {b, 3}], Draw),
{Html, _} = zev_live_rows:render([{b, 3}, {a, 4}], Draw, Cache).
%% Html = <<"<li>3</li><li>4</li>">>
```
""".
-compile(warn_missing_doc).
-export([render/2, render/3]).
-export_type([cache/0]).
-export([collect/3, rows/3]).

-doc "The latest inputs, renderer and row results. Treat as private data.".
-opaque cache() :: {fun((term()) -> iodata()), map()}.

-doc "Render in list order. Keys must be unique by exact Erlang comparison.".
-spec render([{term(), T}], fun((T) -> iodata())) -> {binary(), cache()}.
render(Items, Draw) -> render(Items, Draw, undefined).

-doc """
Reuse a rendered row only for the same key, input and renderer.
Removed rows are absent from the next cache. A duplicate key raises
`duplicate_row_key`. Keep both the list and the data in each row bounded.
""".
-spec render([{term(), T}], fun((T) -> iodata()), cache() | undefined) -> {binary(), cache()}.
render(Items, Draw, Previous) when is_function(Draw, 1) ->
    Before = case Previous of {Draw, Rows} -> Rows; _ -> #{} end,
    {Parts, Next} = lists:mapfoldl(fun({Key, Input}, Acc) ->
        is_map_key(Key, Acc) andalso error(duplicate_row_key, []),
        Entry = case Before of
            #{Key := {Input, _, _, _} = Saved} -> Saved;
            _ ->
                Bin = iolist_to_binary(Draw(Input)),
                {Input, Bin, units(Bin), make_ref()}
        end,
        {element(2, Entry), Acc#{Key => Entry}}
    end, #{}, Items),
    {iolist_to_binary(Parts), {Draw, Next}}.

%% A Live render can return any iodata, even after a template library has
%% flattened the rows. Keep hints local to this synchronous render only.
%% The worker owns the inputs. Only opaque spans leave the worker.
-doc false.
collect(Render, Previous, Limit) ->
    Saved = put(?MODULE, {Previous, #{}, [], 0, Limit}),
    try
        Output = Render(),
        true = iolist_size(Output) =< Limit,
        Html = iolist_to_binary(Output),
        true = is_binary(unicode:characters_to_binary(Html)),
        {_, Next, Groups, _, _} = get(?MODULE),
        %% Also bound retained inputs (including the renderer environment).
        %% A large input can render to a single byte. In that case simply
        %% forgo caching rather than failing an otherwise valid document.
        case Groups =:= [] orelse erlang:external_size(Next) > 2 * Limit of
            true -> {Html, #{}, undefined};
            false -> {Html, Next, index(Html, Next, Groups)}
        end
    after
        case Saved of undefined -> erase(?MODULE); _ -> put(?MODULE, Saved) end
    end.

-doc false.
rows(Scope, Items, Draw) ->
    case get(?MODULE) of
        undefined -> element(1, render(Items, Draw));
        drawing -> error(nested_live_rows, []);
        {Previous, Next, Groups, Count, Remaining} = Context ->
            is_map_key(Scope, Next) andalso error(duplicate_row_scope, []),
            Total = Count + max(1, length(Items)),
            Total =< 2048 orelse error(too_many_live_rows, []),
            {Token, Old} = maps:get(Scope, Previous, {make_ref(), undefined}),
            put(?MODULE, drawing),
            {Html, {_, Rows} = Cache} = try render(Items, Draw, Old)
                after put(?MODULE, Context) end,
            byte_size(Html) =< Remaining orelse error(too_many_row_bytes, []),
            Spans = [span(maps:get(Key, Rows)) || {Key, _} <- Items],
            put(?MODULE, {Previous, Next#{Scope => {Token, Cache}},
                [{Html, Spans} | Groups], Total, Remaining - byte_size(Html)}),
            Html
    end.

span({_, Bin, Units, Ref}) -> {Ref, byte_size(Bin), Units}.

%% Locating the exact emitted bytes never requires parsing HTML. A missing
%% or reordered group simply makes this render ineligible for range copies.
index(Html, Next, Groups) ->
    Scopes = lists:sort([Token || {Token, _} <- maps:values(Next)]),
    {Scopes, locate(lists:reverse(Groups), Html, 0, 0, [])}.

locate([], Html, Pos, Offset, Acc) ->
    {Offset + units(binary:part(Html, Pos, byte_size(Html) - Pos)), lists:reverse(Acc)};
locate([{<<>>, _} | Rest], Html, Pos, Offset, Acc) ->
    locate(Rest, Html, Pos, Offset, Acc);
locate([{Group, Spans} | Rest], Html, Pos, Offset, Acc) ->
    case binary:match(Html, Group, [{scope, {Pos, byte_size(Html) - Pos}}]) of
        nomatch -> undefined;
        {Start, _} ->
            At = Offset + units(binary:part(Html, Pos, Start - Pos)),
            {End, Next, Rows} = lists:foldl(fun
                ({_, 0, _}, State) -> State;
                ({Ref, Size, Len}, {B, U, All}) ->
                    {B + Size, U + Len, [{Ref, B, Size, U, Len} | All]}
            end, {Start, At, Acc}, Spans),
            locate(Rest, Html, End, Next, Rows)
    end.

%% JavaScript String.slice uses UTF-16 units. Count once per changed row.
units(Bin) ->
    byte_size(unicode:characters_to_binary(Bin, utf8, utf16)) div 2.
