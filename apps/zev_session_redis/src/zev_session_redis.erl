-module(zev_session_redis).
-moduledoc """
Shared browser sessions on a single Redis 7 or Valkey 8 primary.

Supervise a dedicated `eredis` client in your application and pass
`{zev_session_redis, zev_session_redis:new(Options)}` to `zev_session:middleware/1`.
Use identical limits and prefix on each application node. The adapter owns no
process, credentials or connections. Configure verified TLS and authentication
on the client for remote connections.

Trust the server, its clock and its writers. Reserve the prefix for this store
and disable eviction. Data contains Erlang terms and CSRF tokens. All readers
must already know any atoms in saved maps. Keep request tracing, slow logs and
backups private. Each operation runs one bounded script using server time,
session strings with expiry and a sorted set of active deadlines. Allow EVAL,
TIME, GET, SET, DEL, ZADD, ZSCORE, ZCOUNT, ZREM and ZREMRANGEBYRANK.

A successful reply acknowledges the primary only. A clock jump affects expiry.
Failover or a restore can lose revocations. Switch to a fresh prefix before
serving traffic after losing acknowledged writes. Cluster routing, replica reads
and automatic retries are unsupported.
""".
-compile(warn_missing_doc).
-behaviour(zev_session_store).
-export([new/1, request/2]).
-export_type([store/0]).

-doc "A reusable reference to an application-owned client and session settings.".
-opaque store() :: map().

-doc """
Validates options without connecting. Required `connection` is a local eredis
client PID or registered name. Required `prefix` is a binary of 1–128 bytes
dedicated to this store. Capacity covers all cookie namespaces in that prefix.

Positive integer defaults are `idle_timeout_ms => 1800000`,
`absolute_timeout_ms => 28800000`, `max_sessions => 10000`,
`max_data_bytes => 16384` (Erlang external term size) and `timeout => 5000`
(milliseconds per call). Each is limited to 2147483647. Unknown or invalid
options raise `{invalid_option, session_redis, Key, Reason}`.
""".
-spec new(map()) -> store().
new(Options) when is_map(Options) ->
    Defaults = #{idle_timeout_ms => 1800000, absolute_timeout_ms => 28800000,
        max_sessions => 10000, max_data_bytes => 16384, timeout => 5000},
    require(map_size(maps:without([connection, prefix | maps:keys(Defaults)], Options)) =:= 0,
        options, unknown_keys),
    Client = maps:get(connection, Options, undefined),
    require((is_pid(Client) andalso node(Client) =:= node()) orelse
        (is_atom(Client) andalso Client =/= undefined), connection, expected_client),
    Prefix = maps:get(prefix, Options, undefined),
    require(is_binary(Prefix) andalso byte_size(Prefix) > 0 andalso byte_size(Prefix) =< 128,
        prefix, expected_prefix),
    Config = maps:merge(Defaults, Options),
    maps:foreach(fun(Key, _) ->
        N = maps:get(Key, Config),
        require(is_integer(N) andalso N > 0 andalso N =< 2147483647, Key, out_of_range)
    end, Defaults),
    Config#{prefix => <<"zev:session:1:", (binary:encode_hex(Prefix))/binary, ":">>};
new(_) -> invalid(options, expected_map).

require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, session_redis, Key, Reason}, []).

-doc """
Runs one `zev_session_store:operation/0`. Returns the shared store result.
Invalid inputs and oversized writes fail locally. Driver failures, timeouts and
unreadable replies return `{error, unavailable}`. A timed-out request may have
committed, so the adapter never replays it.
""".
-spec request(store(), zev_session_store:operation()) ->
    {ok, zev_session_store:snapshot()} | ok | not_found |
    {error, conflict | full | too_large | unavailable | invalid}.
request(Store, Operation) ->
    try prepare(Store, Operation)
    catch
        throw:invalid -> {error, invalid};
        _:_ -> {error, unavailable}
    end.

prepare(S, {load, Key}) -> run(S, load, Key, Key, 0, <<>>, <<>>);
prepare(S, {revoke, Key}) -> run(S, revoke, Key, Key, 0, <<>>, <<>>);
prepare(S, {touch, Key, V}) -> run(S, touch, Key, Key, version(V), <<>>, <<>>);
prepare(S, {save, Key, V, Data}) ->
    write(S, save, Key, Key, version(V), Data, <<>>);
prepare(S, {create, Key, Data, Token}) ->
    write(S, create, Key, Key, 0, Data, Token);
prepare(S, {renew, Key, V, NewKey, Data, Token}) ->
    write(S, renew, Key, NewKey, version(V), Data, Token);
prepare(_, _) -> {error, invalid}.

version(V) when is_integer(V), V > 0 -> V;
version(_) -> throw(invalid).

write(S, Op, Key, NewKey, V, Data, Token) ->
    Check = case Op of
        save -> zev_session_record:valid_data(Data, S);
        _ -> zev_session_record:valid_new(NewKey, Data, Token, S)
    end,
    case Check of
        ok -> run(S, Op, Key, NewKey, V, term_to_binary(Data), Token);
        Error -> Error
    end.

row(Prefix, {Namespace, Hash}) when is_binary(Namespace), byte_size(Namespace) > 0,
        byte_size(Namespace) =< 128, is_binary(Hash), byte_size(Hash) =:= 32 ->
    <<Prefix/binary, "row:", Namespace/binary, Hash/binary>>;
row(_, _) -> throw(invalid).

run(#{connection := Client, prefix := Prefix, timeout := Timeout, idle_timeout_ms := Idle,
      absolute_timeout_ms := Absolute, max_sessions := Max}, Op, Key, NewKey, V, Data, Token) ->
    Command = [~"EVAL", script(), 3, <<Prefix/binary, "active">>, row(Prefix, Key),
        row(Prefix, NewKey), Op, V, Data, Token, Idle, Absolute, Max],
    reply(Op, eredis:q(Client, Command, Timeout)).

reply(load, {ok, ~"missing"}) -> not_found;
reply(revoke, {ok, ~"revoked"}) -> ok;
reply(_, {ok, ~"conflict"}) -> {error, conflict};
reply(create, {ok, ~"full"}) -> {error, full};
reply(Op, {ok, [Version, Token, <<131, 116, _/binary>> = Bytes]})
        when Op =/= revoke, is_binary(Token), byte_size(Token) =:= 64 ->
    %% Only uncompressed external maps. Safe decoding rejects new atoms.
    {Data, Used} = binary_to_term(Bytes, [safe, used]),
    true = Used =:= byte_size(Bytes),
    V = binary_to_integer(Version),
    true = V > 0,
    {ok, #{data => Data, csrf => Token, version => V}};
reply(_, _) -> {error, unavailable}.

%% A row is usable only while its score is in the future. During rotation SET
%% stages the new payload, then a single ZADD admits it and retires the old ID.
%% Even a script error between commands cannot authorize both identifiers.
script() ->
    ~"""
    local index, key, target = unpack(KEYS)
    local op, expected, data, csrf, idle, absolute, capacity = unpack(ARGV)
    local time = redis.call('TIME')
    local now = time[1] * 1000 + math.floor(time[2] / 1000)
    local function live(k)
        return tonumber(redis.call('ZSCORE', index, k) or 0) > now
    end
    local expired = redis.call('ZCOUNT', index, '-inf', now)
    if expired > 0 then
        redis.call('ZREMRANGEBYRANK', index, 0, math.min(expired, 128) - 1)
    end
    local version = '1'
    local limit = now + absolute
    if op == 'create' then
        if live(key) then return 'conflict' end
        if redis.call('ZCOUNT', index, '(' .. now, '+inf') >= tonumber(capacity) then
            return 'full'
        end
    else
        if not live(key) then
            if op == 'load' then return 'missing' end
            return 'conflict'
        end
        if op == 'revoke' then
            if not redis.acl_check_cmd('DEL', key) then return 'denied' end
            redis.call('ZREM', index, key)
            redis.call('DEL', key)
            return 'revoked'
        end
        local row = redis.call('GET', key)
        local v, deadline, start = string.match(row, '^(%d+):(%d+):()')
        local token = string.sub(row, start, start + 63)
        local saved = string.sub(row, start + 64)
        if tonumber(deadline) <= now or #token ~= 64 then return 'invalid' end
        if op == 'load' then return {v, token, saved} end
        if v ~= expected then
            -- The save that moved the version already extended this live row.
            if op == 'touch' then return {v, token, saved} end
            return 'conflict'
        end
        if op == 'renew' then
            if live(target) then return 'conflict' end
        else
            csrf, limit = token, tonumber(deadline)
            if op == 'touch' then
                data, version = saved, v
            else
                version = string.format('%.0f', tonumber(v) + 1)
            end
        end
    end
    local expires = math.min(now + idle, limit)
    local payload = version .. ':' .. limit .. ':' .. csrf .. data
    if not redis.acl_check_cmd('ZADD', index, expires, target) then return 'denied' end
    if op == 'renew' and not redis.acl_check_cmd('DEL', key) then return 'denied' end
    redis.call('SET', target, payload, 'PXAT', expires)
    if op == 'renew' then
        redis.call('ZADD', index, 0, key, expires, target)
        redis.call('DEL', key)
    else
        redis.call('ZADD', index, expires, target)
    end
    return {version, csrf, data}
    """.
