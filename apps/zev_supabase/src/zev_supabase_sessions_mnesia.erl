%% Concrete storage for the Supabase authority; not a persistence adapter API.
-module(zev_supabase_sessions_mnesia).
-moduledoc false.
-compile(warn_missing_doc).
-export([install/2, open/2, commit/4]).

install(#{table := Table} = Store, Client) ->
    try
        case application:load(mnesia) of
            ok -> ok;
            {error, {already_loaded, mnesia}} -> ok
        end,
        {ok, Directory} = application:get_env(mnesia, dir),
        ok = filelib:ensure_dir(filename:join(Directory, "schema.DAT")),
        {ok, _} = application:ensure_all_started(mnesia),
        ok = mnesia:wait_for_tables([schema], 10000),
        [Local] = mnesia:system_info(db_nodes), true = Local =:= node(),
        case mnesia:table_info(schema, storage_type) of
            ram_copies -> {atomic, ok} = mnesia:change_table_copy_type(schema, node(), disc_copies);
            disc_copies -> ok
        end,
        case mnesia:create_table(Table, [{record_name, zev_supabase_token_row},
            {attributes, [key, value]}, {type, ordered_set}, {disc_copies, [node()]},
            {user_properties, [{zev_supabase_sessions_schema, 1}]}]) of
            {atomic, ok} -> ok;
            {aborted, {already_exists, Table}} -> ok
        end,
        ok = ready(Table),
        {atomic, ok} = mnesia:sync_transaction(fun() ->
            mnesia:write_lock_table(Table),
            case mnesia:read(Table, metadata, write) of
                [] ->
                    0 = mnesia:table_info(Table, size),
                    put_meta(Store, #{count => 0, high_water => 0, origin => origin(Client)});
                [_] -> #{origin := Origin} = metadata(Store), true = Origin =:= origin(Client)
            end,
            ok
        end, [], 5),
        ok = mnesia:sync_log(), ok
    catch _:_ -> error({supabase_sessions_setup, Table, check_directory_key_schema_and_table}, []) end.

open(#{table := Table} = Store, Client) ->
    try
        ok = ready(Table),
        {atomic, {Meta, Rows}} = mnesia:sync_transaction(fun() ->
            mnesia:write_lock_table(Table),
            #{count := Count, high_water := Time, origin := Origin} = Meta = metadata(Store),
            true = Origin =:= origin(Client),
            true = is_integer(Count) andalso Count >= 0,
            true = is_integer(Time) andalso Time >= 0,
            Rows = mnesia:foldl(fun
                ({zev_supabase_token_row, {handle, Key}, Value}, Acc) ->
                    Row = unseal_row(Store, Key, Value),
                    #{deadline := Deadline} = Row,
                    [{zev_supabase_token_row, _, true}] = mnesia:read(Table, {expiry, Deadline, Key}, read),
                    Acc#{Key => Row};
                (_, Acc) -> Acc
            end, #{}, Table),
            Count = map_size(Rows),
            true = mnesia:table_info(Table, size) =:= 2 * Count + 1,
            {Meta, Rows}
        end, [], 5),
        ok = mnesia:sync_log(),
        {ok, Meta, Rows}
    catch _:_ -> {error, storage_key_schema_or_origin} end.

%% All mutations, the expiry index, count and clock watermark commit together.
%% Only our explicit abort before the first write has a known outcome.
commit(#{table := Table} = Store, Changes, {HighWater, Anchor}, Deadline) ->
    try
        case mnesia:sync_transaction(fun() ->
            mnesia:write_lock_table(Table),
            {Wall, Mono} = zev_supabase_sessions_clock:sample(),
            Mono < Deadline orelse mnesia:abort(request_expired),
            #{count := Count, high_water := Previous} = Meta = metadata(Store),
            Delta = maps:fold(fun(Key, Row, N) -> N + change(Store, Key, Row) end, 0, Changes),
            NextCount = Count + Delta, true = NextCount >= 0,
            Now = max(Previous, max(Wall, HighWater + max(0, Mono - Anchor))),
            put_meta(Store, Meta#{count => NextCount, high_water => Now}),
            {Now, Mono}
        end, [], 5) of
            {atomic, Clock} -> ok = mnesia:sync_log(), {ok, Clock};
            {aborted, request_expired} -> {error, expired};
            {aborted, _} -> {error, unavailable}
        end
    catch _:_ -> {error, unavailable} end.

change(#{table := Table} = Store, Key, Row) ->
    Existed = case mnesia:read(Table, {handle, Key}, write) of
        [] -> 0;
        [{zev_supabase_token_row, _, Stored}] ->
            #{deadline := OldDeadline} = unseal_row(Store, Key, Stored),
            mnesia:delete(Table, {expiry, OldDeadline, Key}, write), 1
    end,
    case Row of
        deleted -> mnesia:delete(Table, {handle, Key}, write), -Existed;
        #{deadline := NewDeadline} ->
            write(Table, {handle, Key}, seal_row(Store, Key, Row)),
            write(Table, {expiry, NewDeadline, Key}, true), 1 - Existed
    end.

ready(Table) ->
    ok = mnesia:wait_for_tables([Table], 1000),
    [Local] = mnesia:system_info(db_nodes), true = Local =:= node(),
    [Local] = mnesia:table_info(Table, disc_copies),
    [] = mnesia:table_info(Table, ram_copies),
    [] = mnesia:table_info(Table, disc_only_copies),
    ordered_set = mnesia:table_info(Table, type),
    zev_supabase_token_row = mnesia:table_info(Table, record_name),
    [key, value] = mnesia:table_info(Table, attributes),
    1 = proplists:get_value(zev_supabase_sessions_schema, mnesia:table_info(Table, user_properties)),
    ok.

origin(#{host := Host, port := Port}) -> {Host, Port}.
metadata(#{table := Table} = Store) ->
    [{zev_supabase_token_row, metadata, Envelope}] = mnesia:read(Table, metadata, write),
    unseal(Store, metadata, Envelope).
put_meta(#{table := Table} = Store, Meta) -> write(Table, metadata, seal(Store, metadata, Meta)).
write(Table, Key, Value) -> mnesia:write(Table, {zev_supabase_token_row, Key, Value}, write).
seal_row(Store, Key, #{deadline := Deadline} = Row) ->
    #{expiry => Deadline, envelope => seal(Store, {handle, Key, Deadline}, Row)}.
unseal_row(Store, Key, #{expiry := Deadline, envelope := Envelope}) ->
    #{deadline := Deadline} = Row = unseal(Store, {handle, Key, Deadline}, Envelope), Row.

seal(#{table := Table, key := Reveal}, RecordKey, Value) ->
    Nonce = crypto:strong_rand_bytes(12),
    AAD = term_to_binary({zev_supabase_sessions, 1, Table, RecordKey}),
    {Ciphertext, Tag} = crypto:crypto_one_time_aead(aes_256_gcm, Reveal(), Nonce,
        term_to_binary(Value), AAD, 16, true),
    {Nonce, Ciphertext, Tag}.
unseal(#{table := Table, key := Reveal}, RecordKey, {Nonce, Ciphertext, Tag})
        when byte_size(Nonce) =:= 12, byte_size(Tag) =:= 16, byte_size(Ciphertext) =< 16384 ->
    AAD = term_to_binary({zev_supabase_sessions, 1, Table, RecordKey}),
    Plaintext = crypto:crypto_one_time_aead(aes_256_gcm, Reveal(), Nonce,
        Ciphertext, AAD, Tag, false),
    binary_to_term(Plaintext, [safe]).
