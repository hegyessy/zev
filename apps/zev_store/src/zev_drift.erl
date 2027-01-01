-module(zev_drift).
-moduledoc false.
-compile(warn_missing_doc).
-export([report/3, postgres/2, unchanged/2, sqlite/3, incompatible/4]).

%% Compare the last installation with the live table, even if the model
%% has since changed. Model declarations only supply readable index labels.
-doc false.
report(Schemas, Known, Compare) ->
    {ok, #{T => labels(T, Spec, Changes)
           || _ := #{table := T} = Spec <- Schemas,
              {ok, Last} <- [maps:find(atom_to_binary(T), Known)],
              Changes <- [Compare(T, Last)], Changes =/= []}}.

labels(T, Spec, Changes) ->
    Names = #{zev_index:name(T, I) => I || I <- maps:get(indexes, Spec, [])},
    [case Change of
         {Kind, Name} when Kind =:= missing_index; Kind =:= changed_index ->
             {Kind, maps:get(Name, Names, Name)};
         _ -> Change
     end || Change <- Changes].

%% The PostgreSQL journal stores catalog()'s JSON array. Keep expressions,
%% defaults and constraint bodies inside the comparison.
-doc false.
postgres(Last, Current) ->
    try
        {Columns, Keys, Properties} = catalog(Last),
        {Now, Installed, Actual} = catalog(Current),
        Changed = [K || K := V <- maps:iterator(Properties, ordered), maps:get(K, Actual) =/= V],
        differences(columns(Columns, Now) ++ indexes(Keys, Installed) ++ Changed)
    catch error:_ -> [table_definition]
    end.

%% Whether a journal snapshot still describes the live table. The text differs
%% after a server upgrade from PostgreSQL 17 to 18 although nothing changed, so
%% compare what the text says.
-doc false.
unchanged(Same, Same) -> true;
unchanged(Last, Current) ->
    try snapshot(Last) =:= snapshot(Current) catch error:_ -> false end.

%% PostgreSQL 18 lists each NOT NULL column as a constraint; earlier versions
%% list none. Leave those entries out: every column carries its own
%% nullability, so a column that gained or lost NOT NULL still differs.
snapshot(Text) ->
    [Kind, Life, Security, Fields, Rules, Keys, Disabled, Triggers] = json:decode(Text),
    [Kind, Life, Security, Fields, [R || R <- Rules, not not_null(R)], Keys, Disabled, Triggers].

not_null(<<"NOT NULL ", _/binary>>) -> true;
not_null(_) -> false.

catalog(Snapshot) ->
    [Kind, Life, Security, Fields, Rules, Keys, Disabled, Triggers] = snapshot(Snapshot),
    Columns = [{Name, C} || #{~"f1" := Name} = C <:- Fields, is_binary(Name)],
    true = length(Columns) =:= length(Fields),
    {Columns, Keys, #{constraints => Rules, triggers => {Disabled, Triggers},
                      row_security => Security, table_definition => {Kind, Life}}}.

%% Only the journal uses the combined table and index representation.
%% The final STRICT suffix terminates the generated table. Index definitions
%% in this format contain only validated identifiers and fixed SQL.
-doc false.
sqlite(Last, {DDL, Indexes}, Names) ->
    try
        {Offset, Length} = lists:last(binary:matches(Last, ~") STRICT")),
        <<Table:(Offset + Length)/binary, Rest/binary>> = Last,
        [<<>> | Keys] = binary:split(Rest, ~";\n", [global]),
        differences(sqlite_columns(Table, DDL, Names) ++ indexes(Keys, [Sql || {_, Sql} <- Indexes]))
    catch error:_ -> [table_definition]
    end.

sqlite_columns(Same, Same, _) -> [];
sqlite_columns(Last, Current, Names) ->
    try
        {Prefix, Before} = definitions(Last),
        {Prefix, After} = definitions(Current),
        %% Do not mistake a table constraint for a column.
        Names = [Name || {Name, _} <- After],
        differences(columns(Before, After))
    catch error:_ -> [table_definition]
    end.

%% Called only after the exact comparison failed. Name a field without
%% disclosing its default or mistaking an unfamiliar definition for a match.
-doc false.
incompatible(Dialect, Table, Old, New) ->
    try
        Previous = declarations(Dialect, Old),
        Proposed = maps:from_list(declarations(Dialect, New)),
        case [Name || {Name, Def} <- Previous, maps:get(Name, Proposed, missing) =/= Def] of
            [Name | _] -> {changed_field, Table, Name};
            [] -> {incompatible_schema, Table}
        end
    catch error:_ -> {incompatible_schema, Table}
    end.

declarations(sqlite, Sql) -> element(2, definitions(Sql));
declarations(postgres, Sql) -> split(Sql, Sql, 0).

%% Only recognize Ze'ev's CREATE TABLE form. Split at top-level commas,
%% skipping quoted strings (including escaped quotes) and nested CHECKs.
%% Never execute stored SQL or use these diagnostics to approve a migration.
definitions(DDL) ->
    [Prefix, Body] = binary:split(DDL, ~" ("),
    Size = byte_size(Body) - byte_size(~") STRICT"),
    <<Fields:Size/binary, ") STRICT">> = Body,
    {Prefix, split(Fields, Fields, 0)}.

split(<<>>, Field, 0) -> [column(Field)];
split(<<",", Rest/binary>> = Tail, Field, 0) ->
    Next = string:trim(Rest, leading),
    [column(binary:part(Field, 0, byte_size(Field) - byte_size(Tail))) | split(Next, Next, 0)];
split(<<Quote, Rest/binary>>, Field, N) when Quote =:= $'; Quote =:= $" ->
    %% Doubled quotes start a second adjacent quoted segment.
    [_, Tail] = binary:split(Rest, <<Quote>>),
    split(Tail, Field, N);
split(<<"(", Rest/binary>>, Field, N) -> split(Rest, Field, N + 1);
split(<<")", Rest/binary>>, Field, N) when N > 0 -> split(Rest, Field, N - 1);
split(<<"--", _/binary>>, _, _) -> error(unsupported);
split(<<C, Rest/binary>>, Field, N) when C =/= $), C =/= $`, C =/= $[, C =/= $/ ->
    split(Rest, Field, N).

column(Definition) ->
    {match, [Name]} = re:run(Definition, ~S|^"?([a-zA-Z_][a-zA-Z_0-9]*)"?\s|,
                             [{capture, [1], binary}]),
    {binary:copy(Name), Definition}.

columns(Before, After) ->
    Old = maps:from_list(Before),
    New = maps:from_list(After),
    Left = [K || {K, _} <- Before, is_map_key(K, New)],
    Right = [K || {K, _} <- After, is_map_key(K, Old)],
    compare(Old, New, missing_column, extra_column, changed_column) ++
        [column_order || Left =/= Right].

indexes(Same, Same) -> [];
indexes(Before, After) ->
    try compare(index_map(Before), index_map(After), missing_index, extra_index, changed_index)
    catch error:_ -> [indexes]
    end.

index_map(Keys) ->
    maps:from_list([begin
        {match, [Name]} = re:run(SQL, ~S|^CREATE (?:UNIQUE )?INDEX ([a-z_][a-z0-9_]*) ON |,
                                 [{capture, [1], binary}]),
        {binary:copy(Name), SQL}
    end || SQL <- Keys]).

compare(Old, New, Missing, Extra, Changed) ->
    lists:sort([{Missing, K} || K := _ <- Old, not is_map_key(K, New)]) ++
    lists:sort([{Extra, K} || K := _ <- New, not is_map_key(K, Old)]) ++
    lists:sort([{Changed, K} || K := V <- Old, is_map_key(K, New), map_get(K, New) =/= V]).

%% A signature mismatch is authoritative even for unfamiliar catalog formats.
differences([]) -> [table_definition];
differences(Changes) -> Changes.
