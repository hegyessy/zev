%% One card and a permanent receipt for each committed move. The operation
%% namespace belongs to this board and this command only.
-module(board_store).
-moduledoc false.
-export([models/0, install/2, probe/1, read/1, move/3, receipt/3]).
-ifdef(TEST).
-export([locked/5]).
-endif.

models() -> [board_card, board_receipt].

%% Offline provisioning only. Never silently recreate a lost card at boot.
install(Adapter, Database) ->
    {ok, Db} = zev_store:open(Adapter, Database, models()),
    try
        ok = zev_store:migrate(Db),
        case zev_store:all(Db, board_card, #{limit => 2}) of
            {ok, []} ->
                {ok, []} = zev_store:all(Db, board_receipt, #{limit => 1}),
                {ok, _} = zev_store:create(Db, board_card,
                    #{position => ~"todo", version => 0}),
                ok;
            {ok, [_]} -> {ok, _} = read(Db), ok;
            _ -> error(invalid_board)
        end
    after zev_store:close(Db) end.

%% A readable card alone cannot establish that a retry can be reconciled.
probe(Db) ->
    maybe
        {ok, _} ?= read(Db),
        {ok, _} ?= zev_store:all(Db, board_receipt, #{limit => 1}),
        ok
    else
        _ -> {error, unavailable}
    end.

read(Db) ->
    case card(Db) of
        {ok, #{version := V, position := Column}} -> {ok, state(V, Column)};
        Error -> Error
    end.

card(Db) ->
    case zev_store:all(Db, board_card, #{limit => 2}) of
        {ok, [#{version := V, position := Column} = Card]}
                when is_integer(V), V >= 0, V =< 9007199254740991,
                     (Column =:= ~"todo" orelse Column =:= ~"doing" orelse Column =:= ~"done") ->
            {ok, Card};
        {error, busy} = Busy -> Busy;
        _ -> {error, unavailable}
    end.

state(V, Column) -> #{revision => V, column => Column}.

%% Only validated input enters the transaction. The transport's request ID
%% is short-lived and has no part in the durable operation key.
move(Db, {Actor, Guard}, #{~"key" := Key, ~"revision" := V, ~"column" := Column} = Input)
        when map_size(Input) =:= 3, is_integer(V), V >= 0, V < 9007199254740991,
             (Column =:= ~"todo" orelse Column =:= ~"doing" orelse Column =:= ~"done") ->
    case operation(Actor, Key) of
        invalid -> {error, invalid};
        Op -> zev_store:transaction(Db, fun(Tx) -> locked(Tx, Guard, Op, V, Column) end)
    end;
move(_, _, _) -> {error, invalid}.

operation(Actor, Key) when is_binary(Actor), byte_size(Actor) > 0, byte_size(Actor) =< 128,
                           is_binary(Key), byte_size(Key) >= 16, byte_size(Key) =< 64 ->
    case re:run(Key, ~S"^[a-zA-Z0-9_-]+\z", [{capture, none}]) of
        match -> <<(binary:encode_hex(Actor))/binary, $:, (binary:encode_hex(Key))/binary>>;
        nomatch -> invalid
    end;
operation(_, _) -> invalid.

%% SQLite takes the writer lock at BEGIN IMMEDIATE. PostgreSQL takes the
%% card lock at get/3. Always lock in this order, even for receipt reads
%% in the write path. Reauthorize after waiting, before disclosing a result.
locked(Tx, Guard, Op, V, Column) ->
    maybe
        {ok, #{id := Id}} ?= card(Tx),
        {ok, Card} ?= zev_store:get(Tx, board_card, Id),
        case allowed(Guard) of
            true -> apply_move(Tx, Card, Op, V, Column);
            false -> {error, forbidden}
        end
    else
        {error, busy} = Busy -> Busy;
        _ -> {error, unavailable}
    end.

allowed(Guard) ->
    try Guard() =:= true catch _:_ -> false end.

apply_move(Tx, Card, Op, V, Column) ->
    case lookup(Tx, Op) of
        {ok, #{expected := V, position := Column}} ->
            {ok, {replayed, state(V + 1, Column)}};
        {ok, _} -> {error, key_reused};
        not_found when map_get(version, Card) =/= V -> {error, conflict};
        not_found ->
            maybe
                {ok, _} ?= zev_store:update(Tx, Card, #{version => V + 1, position => Column}),
                {ok, _} ?= zev_store:create(Tx, board_receipt,
                    #{operation => Op, expected => V, position => Column}),
                {ok, {applied, state(V + 1, Column)}}
            else
                {error, busy} = Busy -> Busy;
                _ -> {error, unavailable}
            end;
        Error -> Error
    end.

receipt(Db, {Actor, Guard}, Key) ->
    case operation(Actor, Key) of
        invalid -> {error, invalid};
        Op ->
            case allowed(Guard) of
                false -> {error, forbidden};
                true ->
                    case lookup(Db, Op) of
                        {ok, #{expected := V, position := Column}} ->
                            {ok, state(V + 1, Column)};
                        Other -> Other
                    end
            end
    end.

lookup(Db, Op) ->
    case zev_store:all(Db, board_receipt, #{where => #{operation => Op}, limit => 1}) of
        {ok, [Receipt]} -> {ok, Receipt};
        {ok, []} -> not_found;
        _ -> {error, unavailable}
    end.
