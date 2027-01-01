-module(zev_session).
-moduledoc """
Browser sessions with explicit storage and response-carried changes.

Supervise a store, e.g. `zev_session_memory` or `zev_session_mnesia`; place `middleware/1`
before handlers and `zev_csrf`. Cookies hold random identifiers; data/CSRF tokens
stay server-side. Sessions verify neither identity nor permissions. Use `renew/2`
after verified login or privilege changes.

Lookups take the key before the context, as in `get(Key, Ctx, Default)`.
Mutations take the response last, as in `put(Key, Value, Response)`.
`get/2,3` reads the request snapshot. Return mutation helpers' updated response
or render result: effects commit after normal return/successful rendering, before
transmission. Exceptions discard queued effects. `take/2` commits immediately. Commits cannot undo business writes or
cancel handlers. Completed responses carry `Cache-Control: no-store`.

Storage operations are not replayed. A timeout/503 may follow committed session
or business writes; it does not prove failure.
""".
-compile(warn_missing_doc).
-export([middleware/1, get/2, get/3, take/2, put/3, delete/2, renew/2, clear/1,
         origin/1, token/1, ensure/1, guard/1]).

-export_type([options/0, result/0, effect/0]).
-doc """
Required: `store => {Module, Reference}`, cookie `namespace` (1 to 64 ASCII
letters/digits/underscores/hyphens), and exact pathless HTTP(S) `origin`.
Defaults: `development_http => false`, `same_site => lax`, `errors => text`.
Alternatives: `same_site => strict | none`, `errors => json`.

Write the origin as the browser shows it. A scheme's default port may be
written or left out: `https://app.test:443` and `https://app.test` are one
origin, as are `http://localhost:80` and `http://localhost`. Any other port is
part of the origin.

Normal operation requires HTTPS: Secure, HttpOnly, Path=/ cookie named
`__Host-zev_<namespace>`. `development_http => true` permits only loopback HTTP,
names it `zev_dev_<namespace>`, omits Secure, and forbids `same_site => none`.
Only the configured cookie value is validated. Duplicate or malformed session
IDs, control bytes (except horizontal tab) and headers over 8192 bytes are refused.
Ports do not isolate cookies; apps sharing a hostname need distinct namespaces.
Unknown/invalid settings raise `{invalid_option, sessions, Key, Reason}`.
""".
-type options() :: #{store := {module(), term()}, namespace := binary(), origin := binary(),
    development_http => boolean(), same_site => lax | strict | none, errors => text | json}.
%% This shape is shared with the optional view layer without depending on it.
-doc """
HTTP response or render result; mutation helpers preserve its shape and append response-metadata effects.
""".
-type result() :: zev_http:response() | {render, map()} | {render, map(), map()}.
-doc """
Queued operation constructed by response helpers and applied in order after handling/rendering.
""".
-type effect() :: {put, term(), term()} | {delete, term()} | {renew, map()} | clear | ensure.

%% Options are compiled once. Stores are explicit application children, not
%% global application environment or resources owned by a request process.
-doc """
Validates `options/0` once and returns session-loading/committing middleware.
Missing/expired identifiers yield fresh anonymous snapshots; only writes/ensure
allocate storage. Existing successful reads touch idle expiry. Bare responses
with status >=400 neither allocate nor touch; explicit effects commit on any
normal return status.

Errors: malformed/duplicate selected cookie 400, session conflict 409, oversized
data 500, storage failure/capacity 503, in the configured format. Nesting raises
`nested_session_middleware`. Streams permit only `ensure`; other effects raise
`stream_session_mutation`.

409 replaces the handler's response when the session it loaded can no longer
take this request's commit: a put, delete or renew after another request saved
the session, or any commit, including a read's touch, after the session was
cleared, renewed or expired. A request that only reads and is overlapped by a
save keeps its own response; its touch is skipped because that save already
extended the session. A stream in that position still gets 409: its guard is
bound to the version it read, so it could not stay open.

If the key disappears while signing out, the store cannot tell a second
logout from a concurrent sign-in. Return 409 without changing the cookie.
A request that starts without a live session can still clear its cookie.
""".
-spec middleware(options()) -> zev_http:middleware().
middleware(Options) ->
    Config = config(Options),
    fun(Ctx, Next) ->
        case maps:is_key(zev_session, Ctx) of true -> error(nested_session_middleware); false -> ok end,
        case load(Ctx, Config) of
            {ok, Session} ->
                %% A synchronous take can advance the version before Next returns.
                %% Scope that updated snapshot to this invocation, including exceptions.
                Ref = make_ref(),
                Initial = Session#{request_ref => Ref},
                erlang:put(Ref, active),
                try
                    Response = zev_http:validate(Next(Ctx#{zev_session => Initial})),
                    Current = current(Initial),
                    stream_guard(Current, Response, finish(Current, Response))
                after erlang:erase(Ref) end;
            {error, invalid_cookie} -> failure(400, invalid_session_cookie, Config);
            {error, _} -> failure(503, session_unavailable, Config)
        end
    end.

-doc """
Reads the request snapshot, defaulting to `undefined`; queued changes are not visible. Requires session middleware; see `get/3`.
""".
-spec get(term(), zev_http:context()) -> term().
get(Key, Ctx) -> get(Key, Ctx, undefined).
-doc """
Reads a snapshot key with explicit default; missing session context raises `session_middleware_required`.
""".
-spec get(term(), zev_http:context(), term()) -> term().
get(Key, #{zev_session := Session}, Default) ->
    #{snapshot := #{data := Data}} = current(Session),
    maps:get(Key, Data, Default);
get(_, _, _) -> error(session_middleware_required).
-doc """
Removes a stored value before returning it. Call in the handler process
after checking the request origin and CSRF token. Concurrent callers with
the same snapshot cannot both succeed. A failed save returns no value.
This write survives exceptions and rejected responses. Queued edits still
apply later and are invisible to this call.
""".
-spec take(term(), zev_http:context()) -> {ok, term()} | not_found | {error, unavailable}.
take(Key, #{zev_session := #{request_ref := Ref} = Initial}) ->
    #{snapshot := #{data := Data}} = Session = current(Initial),
    case erlang:get(Ref) of
        undefined -> {error, unavailable};
        _ -> take_value(maps:take(Key, Data), Session)
    end;
take(_, _) -> error(session_middleware_required).

take_value(error, _) -> not_found;
take_value({Value, Rest}, #{snapshot := #{version := V}, request_ref := Ref,
                            key := Id, config := Config} = Session) ->
    case store(Config, {save, Id, V, Rest}) of
        {ok, Snapshot} ->
            erlang:put(Ref, Session#{snapshot => Snapshot}),
            {ok, Value};
        {error, conflict} -> not_found;
        _ -> {error, unavailable}
    end.

current(#{request_ref := Ref} = Initial) ->
    case erlang:get(Ref) of #{} = Session -> Session; _ -> Initial end;
current(Session) -> Session.

-doc """
Queues a key/value change on the returned response/render result. Commit compares the captured version; concurrent changes may return 409.
""".
-spec put(term(), term(), result()) -> result().
put(Key, Value, Response) -> queue({put, Key, Value}, Response).
-doc """
Queues key removal, permitting absent keys. Return the updated response/render result to commit.
""".
-spec delete(term(), result()) -> result().
delete(Key, Response) -> queue({delete, Key}, Response).
%% Login/privilege changes replace data and rotate both credentials.
-doc """
Queues replacement of all data and rotation of identifier/CSRF token after
verified login or privilege change. Existing sessions are atomically replaced
only if the captured version matches; stale requests conflict. Resets idle and
absolute lifetimes; fetch a new token after the response. Fresh contexts store
their already fresh identifier/token with the supplied data.
""".
-spec renew(map(), result()) -> result().
renew(Data, Response) when is_map(Data) -> queue({renew, Data}, Response).
-doc """
Queues revocation and cookie removal, e.g. logout. Later saves/touches cannot
restore the old session; business work already performed is not undone.
If a concurrent request retires the loaded key, the response becomes 409
without a cookie change. Reload before offering sign-out again.
A subsequent put/delete/renew raises `session_change_after_clear` at commit;
repeated clear/ensure preserve pending revocation.
""".
-spec clear(result()) -> result().
clear(Response) -> queue(clear, Response).
-doc """
Queues creation of a fresh session or touch of an existing one, preserving data. The only permitted session effect on streaming responses.
""".
-spec ensure(result()) -> result().
ensure(Response) -> queue(ensure, Response).
-doc "Return the configured canonical browser origin. Requires session middleware.".
-spec origin(zev_http:context()) -> binary().
origin(#{zev_session := #{config := #{origin := Origin}}}) -> Origin;
origin(_) -> error(session_middleware_required, []).
-doc """
Returns the snapshot CSRF token; requires session middleware. Expose in forms
or response bodies, never URLs. Fresh tokens become usable after ensure/write.
""".
-spec token(zev_http:context()) -> binary().
token(#{zev_session := #{snapshot := #{csrf := Token}}}) -> Token;
token(_) -> error(session_middleware_required).

%% Recheck the captured session version without extending its idle lifetime.
%% A fresh session becomes valid only after its response ensures or writes it.
-doc """
Captures a zero-argument session-version check; requires session middleware.
Reloads without extending idle expiry; true only while the captured version is
current. Expiry, renewal, revocation, writes or storage failure return false.
Fresh sessions pass only after ensure/write. Verifies no application permissions
and cannot cancel running work.
""".
-spec guard(zev_http:context()) -> fun(() -> boolean()).
guard(#{zev_session := Session}) -> session_guard(current(Session));
guard(_) -> error(session_middleware_required).

session_guard(#{config := Config, key := Key, snapshot := #{version := Version}}) ->
    fun() ->
        case store(Config, {load, Key}) of
            {ok, #{version := Version}} -> true;
            _ -> false
        end
    end.

queue(Op, #{status := _} = Response) -> append_effect(Op, Response);
queue(Op, {render, Data}) -> queue(Op, {render, Data, #{}});
queue(Op, {render, Data, Options}) ->
    %% Response metadata is forwarded only after rendering succeeds.
    Meta = maps:get(response_metadata, Options, #{}),
    {render, Data, Options#{response_metadata => append_effect(Op, Meta)}}.

append_effect(Op, Metadata) ->
    Metadata#{zev_session => maps:get(zev_session, Metadata, []) ++ [Op]}.

config(Options) ->
    Defaults = #{development_http => false, same_site => lax, errors => text},
    Allowed = [store, namespace, origin, development_http, same_site, errors],
    zev_options:allowed(Options, Allowed, sessions),
    Config = maps:merge(Defaults, Options),
    Store = zev_options:required(Config, store, sessions),
    require(case Store of {M, _} when is_atom(M) -> true; _ -> false end,
        store, expected_adapter_and_reference),
    Namespace = zev_options:required(Config, namespace, sessions),
    Origin = zev_options:required(Config, origin, sessions),
    #{development_http := Dev, same_site := Site, errors := Errors} = Config,
    require(is_binary(Namespace) andalso byte_size(Namespace) > 0 andalso
        byte_size(Namespace) =< 64 andalso
        re:run(Namespace, ~B/^[a-zA-Z0-9_-]+\z/, [{capture, none}]) =:= match,
        namespace, expected_cookie_namespace),
    require(is_boolean(Dev), development_http, expected_boolean),
    require(lists:member(Site, [lax, strict, none]), same_site, expected_lax_strict_or_none),
    require(lists:member(Errors, [text, json]), errors, expected_text_or_json),
    require(zev_origin:valid(Origin), origin, expected_origin_without_path),
    case Dev of
        true ->
            require(zev_origin:loopback(Origin), origin, development_requires_loopback_http),
            require(Site =/= none, same_site, none_requires_https);
        false -> require(case Origin of <<"https://", _/binary>> -> true; _ -> false end,
            origin, https_required)
    end,
    Name = case Dev of true -> <<"zev_dev_", Namespace/binary>>;
                            false -> <<"__Host-zev_", Namespace/binary>> end,
    %% CSRF and callback checks compare this with the bytes a browser sends.
    Config#{origin => zev_origin:canonical(Origin), cookie => Name,
        cookie_options => #{path => <<"/">>, secure => not Dev,
            http_only => true, same_site => Site}}.

require(Test, Key, Reason) -> zev_options:require(Test, sessions, Key, Reason).

load(#{request := #{headers := Headers}}, Config) ->
    case cookie(maps:get(<<"cookie">>, Headers, <<>>), maps:get(cookie, Config)) of
        {ok, Id} ->
            Key = key(Id, Config),
            case store(Config, {load, Key}) of
                {ok, Snapshot} -> {ok, #{config => Config, id => Id, key => Key, snapshot => Snapshot, fresh => false}};
                not_found -> {ok, fresh(Config)};
                _ -> {error, unavailable}
            end;
        absent -> {ok, fresh(Config)};
        invalid -> {error, invalid_cookie}
    end.

fresh(Config) ->
    Id = random(),
    #{config => Config, id => Id, key => key(Id, Config), fresh => true,
      snapshot => #{data => #{}, csrf => random(), version => 1}}.
random() -> binary:encode_hex(crypto:strong_rand_bytes(32)).
key(Id, #{namespace := Namespace}) -> {Namespace, crypto:hash(sha256, Id)}.
store(#{store := {Module, Ref}}, Op) -> zev_session_store:call(Module, Ref, Op).

%% The session check of every stream of an existing or ensured session, and
%% the only one a Live stream has. A handler that also passed
%% `zev_session:guard/1` as `authorize` would load the session twice per check.
stream_guard(#{fresh := Fresh} = Session, Original, #{stream := Stream} = Response) ->
    Existing = maps:get(authorize, Stream),
    Current = session_guard(Session),
    Guard = fun() -> Current() andalso Existing() end,
    case not Fresh orelse lists:member(ensure, maps:get(zev_session, Original, [])) of
        true -> Response#{stream => Stream#{authorize => Guard}};
        false -> Response
    end;
stream_guard(_, _, Response) -> Response.

finish(Session, Response0) ->
    Ops = maps:get(zev_session, Response0, []),
    case maps:is_key(stream, Response0) andalso lists:any(fun(Op) -> Op =/= ensure end, Ops) of
        true -> error(stream_session_mutation);
        false -> ok
    end,
    Response = maps:remove(zev_session, Response0),
    %% Explicit operations commit after any normally returned response. Bare
    %% rejections do not allocate or touch a session; exceptions never get here.
    case Ops =:= [] andalso maps:get(status, Response) >= 400 of
        true -> private(Response);
        false -> commit(Session, Ops, Response)
    end.

commit(#{config := Config, snapshot := Snapshot} = Session, Ops, Response) ->
    {Action, Data} = lists:foldl(fun operation/2, {read, maps:get(data, Snapshot)}, Ops),
    case persist(Action, Data, Session) of
        {ok, none} -> private(Response);
        %% A read overlapped by a save keeps its response. A stream cannot: its
        %% guard is bound to the version it read and would end it at once.
        {ok, overlapped} when is_map_key(stream, Response) -> failure(409, session_conflict, Config);
        {ok, overlapped} -> private(Response);
        {ok, {cookie, Id}} -> private(set_cookie(Id, Config, Response));
        {ok, clear} -> private(zev_http:cookie(maps:get(cookie, Config), <<>>,
            (maps:get(cookie_options, Config))#{max_age => 0}, Response));
        {error, conflict} -> failure(409, session_conflict, Config);
        {error, too_large} -> failure(500, session_data_too_large, Config);
        _ -> failure(503, session_unavailable, Config)
    end.
operation(ensure, {read, Data}) -> {ensure, Data};
operation(ensure, Acc) -> Acc;
operation({put, K, V}, {Action, Data}) when Action =/= clear -> {write_action(Action), Data#{K => V}};
operation({delete, K}, {Action, Data}) when Action =/= clear -> {write_action(Action), maps:remove(K, Data)};
operation({renew, Data}, {Action, _}) when Action =/= clear -> {renew, Data};
operation(clear, _) -> {clear, #{}};
operation(_, {clear, _}) -> error(session_change_after_clear).
write_action(renew) -> renew;
write_action(_) -> write.

persist(clear, _, #{fresh := true}) -> {ok, clear};
persist(clear, _, #{config := Config, key := Key}) ->
    case store(Config, {revoke, Key}) of
        ok -> {ok, clear};
        %% A missing key can mean a concurrent renewal. Only confirm a
        %% loaded session's logout if this request actually revoked it.
        Error -> Error
    end;
persist(read, _, #{fresh := true}) -> {ok, none};
persist(renew, Data, #{fresh := false, config := Config, key := Key, snapshot := #{version := V}}) ->
    NewId = random(),
    result(store(Config, {renew, Key, V, key(NewId, Config), Data, random()}), {cookie, NewId});
persist(_, Data, #{fresh := true, config := Config, key := Key, id := Id, snapshot := #{csrf := Csrf}}) ->
    result(store(Config, {create, Key, Data, Csrf}), {cookie, Id});
persist(write, Data, #{config := Config, key := Key, snapshot := #{version := V}}) ->
    result(store(Config, {save, Key, V, Data}), none);
persist(_, _, #{config := Config, key := Key, snapshot := #{version := V}}) ->
    case store(Config, {touch, Key, V}) of
        {ok, #{version := V}} -> {ok, none};
        %% Another request saved this live session first; the store changed nothing.
        {ok, _} -> {ok, overlapped};
        Error -> Error
    end.
result({ok, _}, Cookie) -> {ok, Cookie};
result(Error, _) -> Error.

set_cookie(Id, Config, Response) ->
    zev_http:cookie(maps:get(cookie, Config), Id, maps:get(cookie_options, Config), Response).
private(Response) -> zev_http:header(<<"cache-control">>, <<"no-store">>, Response).
failure(Status, Code, #{errors := Format}) ->
    Response = case Format of
        json -> zev_http:json(Status, #{error => Code});
        text -> zev_http:text(Status, message(Code))
    end,
    private(Response).

message(session_conflict) -> <<"Your session changed in another request. Reload the page before trying again.">>;
message(invalid_session_cookie) -> <<"Invalid session cookie. Clear this site's cookies and try again.">>;
message(session_unavailable) -> <<"Session storage is unavailable. Please try again shortly.">>;
message(session_data_too_large) -> <<"Session data could not be saved.">>.

%% Parse bytes, not Unicode. A widget's cookie value has no bearing on the
%% session. Keep header framing and the selected name and ID strict.
cookie(Header, Name) when is_binary(Header), byte_size(Header) =< 8192 ->
    case valid_header(Header) of
        true -> select_cookie(binary:split(Header, ~";", [global]), Name, absent);
        false -> invalid
    end;
cookie(_, _) -> invalid.

%% Reject control bytes anywhere, including other cookies. Horizontal
%% tabs are allowed as whitespace and high bytes stay opaque.
valid_header(<<>>) -> true;
valid_header(<<C, Rest/binary>>) when C =:= 9; C >= 32, C =/= 127 -> valid_header(Rest);
valid_header(_) -> false.

upper_hex(<<>>) -> true;
upper_hex(<<C, Rest/binary>>) when C >= $0, C =< $9; C >= $A, C =< $F -> upper_hex(Rest);
upper_hex(_) -> false.

select_cookie([], _, Found) -> Found;
select_cookie([Pair | Rest], Name, Found) ->
    case binary:split(trim_cookie(Pair), ~"=") of
        [Name, Id] when Found =:= absent ->
            case byte_size(Id) =:= 64 andalso upper_hex(Id) of
                true -> select_cookie(Rest, Name, {ok, Id});
                false -> invalid
            end;
        [Key | _] ->
            case trim_cookie(Key) of
                Name -> invalid;
                _ -> select_cookie(Rest, Name, Found)
            end
    end.

trim_cookie(<<C, Rest/binary>>) when C =:= 32; C =:= 9 -> trim_cookie(Rest);
trim_cookie(<<>>) -> <<>>;
trim_cookie(Bytes) -> trim_end(Bytes, byte_size(Bytes)).

trim_end(Bytes, N) ->
    case binary:at(Bytes, N - 1) of
        C when C =:= 32; C =:= 9 -> trim_end(Bytes, N - 1);
        _ -> binary:part(Bytes, 0, N)
    end.
