%% Token rotation commits here, independently of a browser response's session CAS.
-module(zev_supabase_sessions).
-moduledoc """
Application-owned single-node authority for Supabase login tokens.

Start with `#{client => Client}`; store only `establish/3`'s opaque handle in
browser sessions. `context/2` returns identity and access without tokens. Requests
for one handle share refresh; browser saves never own token rotation. Tokens are
reused until 30 seconds before expiry, so provider revocation is observed at
refresh. Never log `access/2` tokens. Auth operations have a 15-second deadline.

Memory is default; see `start_link/1` for limits and durable options.
Durability requires an external random 32-byte key, persistent `mnesia.dir`
configured before Mnesia starts, stable node identity and explicit `install/1`.
Startup never installs tables or falls back to memory. Wrong key, changed
provider origin, corrupt records or clock behind persisted time fail closed.
Restarts and downtime preserve durable lifetimes. Encryption protects stored token
payloads and backups, not trusted host access. Key changes or older-backup restores
require deliberately invalidating sessions with fresh tables; restored backups
cannot safely recover later revocations.

Rotate the storage key by draining traffic, stopping the authority, and
installing a fresh table with a new independent key. Switch the table name
and key together before restarting. Everyone signs in again. Keep the old
table offline and retire its key and backups under your retention policy.
There is no in-place key migration. Only durable mutations rewrite metadata
after startup. Idle cleanup with no changes performs no writes.

Durable refresh syncs a credential-free intent before contacting Supabase and
verified replacement tokens before acknowledgement. Unfinished refresh requires
sign-in after restart. A deadline missed before writing fails
only that request. Storage failures, including an uncertain write or failed log
sync, disable the authority until restart. Never replay uncertain writes. Durability assumes storage honors sync.
`revoke/2` acknowledges local revocation; `logout/2` also waits for remote results.

Server-only PKCE credentials and flow/recovery handles disappear on restart. Recovery
cannot authorize data access. Password reset invalidates local logins before
the provider update. Overlapping login and confirmation results are refused
only for the account being reset, after the provider identifies it. A fresh
sign-in can be attempted after the reset finishes. If the local revocation
cannot be saved in time, the update is not sent. Request a new recovery link.
""".
-compile(warn_missing_doc).
-behaviour(gen_server).
-export([start_link/1, child_spec/1, install/1, establish/3, access/2, context/2,
         logout/2, revoke/2, sign_up/4, recover/3, confirm/3, reset_password/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, format_status/1]).

-define(REQUEST_MS, 15000).
-define(FLOW_MS, 600000).
-define(MAX_ROW_BYTES, 16384).

-doc """
Returns a supervisor child specification using `start_link/1` options.

Validates shapes immediately; keeps encryption keys in a closure. Child ID:
`name`, default `zev_supabase_sessions`. Use distinct names for multiple authorities.
""".
child_spec(Options) ->
    Config = config(Options),
    %% Supervisor child specifications must not print the encryption key.
    #{id => maps:get(name, Config, ?MODULE), start => {?MODULE, start_link, [Config]}}.
-doc """
Starts a linked authority with the `gen_server:start_link` result.

Required: `client`, normally a publishable `zev_supabase` client. Optional `name`: local atom or
`{via, Module, Name}`; omitted for unnamed memory processes. Positive integers:
`idle_timeout_ms` (1800000), `absolute_timeout_ms` (28800000), `max_sessions`
(10000), `cleanup_interval_ms` (1000), `refresh_timeout_ms` (15000).
The default `max_sessions_per_user` is 32 or half the global limit, whichever
is smaller (minimum one). A full account keeps its existing logins and refuses
new ones. Pending account flows can use at most half the global limit, rounded
up. Continue to rate limit authentication at the edge. `store` defaults to `memory`.

Durable store: `{mnesia, #{table => Table, key => Key}}`. `Table` is a trusted
atom excluding `undefined`/`schema` and becomes the local process name. `Key`:
32 random bytes or a zero-argument function returning those same bytes.
Configure persistent `mnesia.dir`, then call `install/1` before serving. Startup
validates existing table, key, provider origin and clock watermark; never
installs tables or falls back to memory.

Invalid options raise `{invalid_option, supabase_sessions, Key, Reason}`.
Nested store settings use `{store, table}` or `{store, key}` as `Key`; unknown
keys report `options, unknown_keys` (or `{store, options}`) without printing them.
Reasons describe requirements without supplied values. `client` is required but
remains opaque: configuration does not inspect its contents. Storage/clock failures
return `{error, {supabase_sessions_not_ready, Reason}}`.
""".
start_link(Options) ->
    Config = config(Options),
    case maps:find(name, Config) of
        {ok, Name} when is_atom(Name) -> gen_server:start_link({local, Name}, ?MODULE, Config, []);
        {ok, {via, _, _} = Name} -> gen_server:start_link(Name, ?MODULE, Config, []);
        error -> gen_server:start_link(?MODULE, Config, [])
    end.
-doc """
Installs/checks durable token storage; returns `ok`.

Use `start_link/1`'s durable options and externally preserved key. Configure
`mnesia.dir` first; run before ordinary startup. May start Mnesia and create its
disk schema/table; repeated calls validate storage/provider origin.
Memory options raise
`{invalid_option, supabase_sessions, store, expected_mnesia_store}`; setup failure raises
`{supabase_sessions_setup, Table, check_directory_key_schema_and_table}`.
""".
install(Options) ->
    case config(Options) of
        #{store := {mnesia, Store}, client := Client} -> zev_supabase_sessions_mnesia:install(Store, Client);
        _ -> invalid(store, expected_mnesia_store)
    end.

-doc """
Authenticates email/password, verifies the Auth user and creates a login.

Returns `{ok, OpaqueHandle, UserUUID}` or `{error, unauthorized | unavailable}`.
Store only the handle in browser sessions. Pending work shares `max_sessions`
capacity; lifetime starts at credential commit. Operation deadline: 15 seconds.
""".
-spec establish(gen_server:server_ref(), binary(), binary()) ->
    {ok, binary(), binary()} | {error, unauthorized | unavailable}.
establish(Authority, Email, Password) -> request(Authority, {establish, Email, Password}).
-doc """
Returns `{ok, UserUUID, AccessToken}` for a live handle; never log the token.

Touches idle expiry without extending absolute expiry. Reuses tokens with more
than 30 seconds left; otherwise concurrent callers share one refresh (at most
100 waiters). Each caller keeps its own deadline. The provider job has a
separate timeout from the moment refresh starts. Verifies replacement credentials against the same user before
commit; failed refresh removes the login.

Absent/expired handles return `{error, unauthorized}`; service/capacity/storage
failures return `{error, unavailable}`. Prefer `context/2` for repositories.
""".
-spec access(gen_server:server_ref(), term()) ->
    {ok, binary(), binary()} | {error, unauthorized | unavailable}.
access(Authority, Handle) -> request(Authority, {access, Handle}).
-doc """
Returns `{ok, Context}` with identity/scoped access, without exposing tokens.

Shares `access/2`'s idle touch, refresh coordination and errors. Keep the context
request-local. Recovery/pending confirmation handles return `{error, unauthorized}`.
""".
-spec context(gen_server:server_ref(), term()) ->
    {ok, zev_supabase_context:context()} | {error, unauthorized | unavailable}.
context(Authority, Handle) -> request(Authority, {context, Handle}).
-doc """
Commits local login revocation, then waits for provider logout.

Absent/expired handles return `ok`. Remote failure returns `{error, unavailable}`
after local revocation has taken effect. `revoke/2` acknowledges without waiting
for remote results. Issued provider access tokens may remain valid.
""".
-spec logout(gen_server:server_ref(), term()) -> ok | {error, unavailable}.
logout(Authority, Handle) -> request(Authority, {logout, Handle}).
-doc """
Retires login, flow or recovery handles; missing handles return `ok`.

Syncs durable local revocation before acknowledgement; remote logout runs
asynchronously. Storage/authority failures return `{error, unavailable}`.
Cancels this flow's running confirmation and prevents running resets from
restoring the handle. Issued provider access tokens may remain valid.
""".
-spec revoke(gen_server:server_ref(), term()) -> ok | {error, unavailable}.
revoke(Authority, Handle) -> request(Authority, {revoke, Handle}).
-doc """
Starts PKCE signup: `{ok, FlowHandle}` or `{error, rejected | unavailable}`.

Calls `zev_supabase_auth:sign_up/5` with a server-generated verifier and fixed
configured callback URL. Store the handle in the initiating browser session;
pass it with the returned code to `confirm/3`. Flows expire ten minutes after
start or on restart. Present identical accepted/rejected messages publicly.
""".
sign_up(Authority, Email, Password, Redirect) -> request(Authority, {sign_up, Email, Password, Redirect}).
-doc """
Starts PKCE recovery: `{ok, FlowHandle}` or `{error, rejected | unavailable}`.

Uses `sign_up/4`'s fixed callback, server-held verifier and ten-minute/restart
expiry. The handle grants no login/data access. Call `confirm/3`, then use its
restricted result only with `reset_password/3`.
""".
recover(Authority, Email, Redirect) -> request(Authority, {recover, Email, Redirect}).
-doc """
Consumes a flow before its one-time provider code exchange, including uncertain
network outcomes.

Returns `{ok, signup, LoginHandle, UserUUID}` or
`{ok, recovery, RecoveryHandle}`; recovery cannot authorize data requests and
expires by the original flow deadline. Missing/expired flows, invalid codes,
failed verification or service/storage failures return
`{error, unauthorized | unavailable}`.
""".
confirm(Authority, Flow, Code) -> request(Authority, {confirm, Flow, Code}).
-doc """
Consumes restricted recovery authorization to update the provider password.

Returns `ok` or `{error, rejected | unauthorized | unavailable}`. Invalidates
that user's local logins before updating. A definite rejection permits a
retry within the original lifetime, up to three attempts per handle. The
third rejection returns `unauthorized` and requires a new recovery link.
Other outcomes consume the handle. Creates no login: clear
the browser session and require fresh sign-in after success.
""".
reset_password(Authority, Handle, Password) -> request(Authority, {reset_password, Handle, Password}).

request(Authority, Operation) ->
    Deadline = mono_ms() + ?REQUEST_MS,
    try gen_server:call(Authority, {request, Deadline, Operation}, ?REQUEST_MS + 1000)
    catch exit:_ -> {error, unavailable} end.
config(Options) when is_map(Options) ->
    Defaults = #{idle_timeout_ms => 1800000, absolute_timeout_ms => 28800000,
        max_sessions => 10000, cleanup_interval_ms => 1000, refresh_timeout_ms => ?REQUEST_MS},
    Allowed = [name, client, store, max_sessions_per_user | maps:keys(Defaults)],
    require(map_size(maps:without(Allowed, Options)) =:= 0, options, unknown_keys),
    _ = required(Options, client, client),
    case maps:find(name, Options) of
        error -> ok;
        {ok, N} when is_atom(N) -> ok;
        {ok, {via, M, _}} when is_atom(M) -> ok;
        _ -> invalid(name, expected_local_or_via_name)
    end,
    Merged = maps:merge(Defaults, Options),
    maps:foreach(fun(K, _) ->
        V = maps:get(K, Merged),
        require(is_integer(V) andalso V > 0, K, expected_positive_integer)
    end, Defaults),
    require(maps:get(refresh_timeout_ms, Merged) =< ?REQUEST_MS,
        refresh_timeout_ms, exceeds_request_timeout),
    Max = maps:get(max_sessions, Merged),
    PerUser = maps:get(max_sessions_per_user, Merged, max(1, min(32, Max div 2))),
    require(is_integer(PerUser) andalso PerUser > 0 andalso PerUser =< Max,
        max_sessions_per_user, expected_within_capacity),
    Config = Merged#{max_sessions_per_user => PerUser},
    case maps:get(store, Config, memory) of
        memory -> Config#{store => memory};
        {mnesia, Store} -> durable_config(Store, Config);
        _ -> invalid(store, expected_memory_or_mnesia)
    end;
config(_) -> invalid(options, expected_map).

durable_config(Store, Config) when is_map(Store) ->
    require(map_size(maps:without([table, key], Store)) =:= 0,
        {store, options}, unknown_keys),
    Table = required(Store, table, {store, table}),
    require(is_atom(Table) andalso Table =/= undefined andalso Table =/= schema,
        {store, table}, expected_table_atom),
    Key = required(Store, key, {store, key}),
    Reveal = encryption_key(Key),
    require(maps:get(name, Config, Table) =:= Table, name, expected_store_table_name),
    Config#{name => Table, store => {mnesia, Store#{key => Reveal}}};
durable_config(_, _) -> invalid({store, options}, expected_map).

encryption_key(Key) when is_binary(Key), byte_size(Key) =:= 32 -> fun() -> Key end;
encryption_key(Reveal) when is_function(Reveal, 0) ->
    %% An application callback may throw credentials in its reason or stack.
    Key = try Reveal() catch _:_ -> invalid_key end,
    require(is_binary(Key) andalso byte_size(Key) =:= 32,
        {store, key}, expected_32_byte_key),
    Reveal;
encryption_key(_) -> invalid({store, key}, expected_32_byte_key).

required(Options, Key, Path) ->
    case maps:find(Key, Options) of
        {ok, Value} -> Value;
        error -> invalid(Path, required)
    end.
require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, supabase_sessions, Key, Reason}, []).
mono_ms() -> erlang:monotonic_time(millisecond).
handle_key(Handle) when is_binary(Handle), byte_size(Handle) =:= 64 -> crypto:hash(sha256, Handle);
handle_key(_) -> invalid.
new_handle() -> binary:encode_hex(crypto:strong_rand_bytes(32)).

-doc false.
init(Config) ->
    process_flag(sensitive, true),
    process_flag(trap_exit, true),
    Result = try initialize(Config)
        catch _:_ -> {stop, {supabase_sessions_not_ready, corrupt_record}} end,
    case Result of
        {stop, _} -> logger:error(#{event => supabase_sessions_start_failed});
        _ -> ok
    end,
    Result.
initialize(Config) ->
    case restore(Config) of
        {ok, HighWater, Rows} ->
            {Wall, Mono} = zev_supabase_sessions_clock:sample(),
            case zev_supabase_sessions_clock:start(Wall, Mono, HighWater) of
                {ok, Clock} ->
                    State = Config#{rows => #{}, user_counts => #{}, expiry => gb_trees:empty(), jobs => #{}, monitors => #{},
                        flows => #{}, recoveries => #{}, dirty => #{}, clock => Clock, now => Wall,
                        unavailable => false},
                    Loaded = maps:fold(fun restore_row/3, State, Rows),
                    %% Loading ready rows is not a rewrite; only unfinished intents are deleted.
                    Dirty = maps:filter(fun(_, Value) -> Value =:= deleted end, maps:get(dirty, Loaded)),
                    case persist(Loaded#{dirty => Dirty}, Mono + ?REQUEST_MS) of
                        {ok, Ready} ->
                            schedule(Ready),
                            {ok, Ready};
                        {error, _} -> {stop, {supabase_sessions_not_ready, storage_unavailable}}
                    end;
                {error, clock_behind} -> {stop, {supabase_sessions_not_ready, clock_behind}}
            end;
        {error, Reason} -> {stop, {supabase_sessions_not_ready, Reason}}
    end.
restore_row(Key, Row, State) ->
    case valid_row(Row) of
        true ->
            case maps:get(status, Row) of
                ready -> insert(Key, Row, State);
                refreshing ->
                    %% The provider may have consumed the old token before the crash.
                    Dirty = maps:get(dirty, State),
                    State#{dirty => Dirty#{Key => deleted}}
            end;
        false -> error(corrupt_record, [])
    end.
restore(#{store := memory}) -> {ok, 0, #{}};
restore(#{store := {mnesia, Store}, client := Client}) ->
    case zev_supabase_sessions_mnesia:open(Store, Client) of
        {ok, #{high_water := Time}, Rows} -> {ok, Time, Rows};
        Error -> Error
    end.
valid_row(#{user := User, born := Born, deadline := Deadline, absolute_deadline := Absolute, status := Status} = Row) ->
    is_binary(User) andalso byte_size(User) > 0 andalso is_integer(Born) andalso Born >= 0
        andalso is_integer(Deadline) andalso Deadline >= Born
        andalso is_integer(Absolute) andalso Absolute >= Deadline
        andalso case Status of
            ready -> valid_tokens(maps:get(tokens, Row, undefined));
            refreshing -> not maps:is_key(tokens, Row);
            _ -> false
        end;
valid_row(_) -> false.
valid_tokens(#{~"access_token" := Access, ~"refresh_token" := Refresh, ~"expires_at" := Expiry} = Tokens) ->
    map_size(Tokens) =:= 3 andalso is_binary(Access) andalso byte_size(Access) > 0
        andalso is_binary(Refresh) andalso byte_size(Refresh) > 0 andalso is_integer(Expiry)
        andalso erlang:external_size(Tokens) < ?MAX_ROW_BYTES - 512;
valid_tokens(_) -> false.

-doc false.
handle_call({request, Deadline, Operation}, From, #{unavailable := false} = State) ->
    case mono_ms() < Deadline of
        true ->
            Clean = cleanup(advance(State), 128),
            case flush_changes(Clean, Deadline) of
                {ok, Ready} ->
                    Normalized = normalize(Operation),
                    Now = maps:get(now, Ready),
                    Transition = operate(Normalized, From, Deadline, Now, Ready),
                    finish_operation(Transition, Deadline, Normalized, Ready);
                {error, Failed} -> {reply, {error, unavailable}, Failed}
            end;
        false -> {reply, {error, unavailable}, State}
    end;
handle_call(_, _, State) -> {reply, {error, unavailable}, State}.
normalize({revoke, Handle}) -> {revoke, handle_key(Handle), Handle};
normalize({Kind, Handle}) when Kind =:= access; Kind =:= context; Kind =:= logout ->
    {Kind, handle_key(Handle)};
normalize(Operation) -> Operation.
finish_operation({reply, Result, State}, Deadline, Operation, Before) ->
    %% An expired touch must not extend the session in memory. Keep removals
    %% (including cancelled jobs) pending for the next successful sync.
    OnExpiry = case {Operation, Result} of
        {{access, _}, {ok, _, _}} -> Before;
        {{context, _}, {ok, _}} -> Before;
        _ -> State
    end,
    case flush_changes(State, Deadline, fun() -> OnExpiry end) of
        {ok, Next} ->
            {Checked, Final} = check_authorized_reply(Operation, Result, Next, Deadline),
            {reply, Checked, Final};
        {error, Next} -> {reply, {error, unavailable}, Next}
    end;
%% Jobs commit any required intent before starting the provider call.
finish_operation({noreply, State}, _, _, _) -> {noreply, State}.
check_authorized_reply({Kind, Key}, {ok, _} = Result, State, Deadline)
        when Kind =:= context -> check_live_reply(Key, Result, State, Deadline);
check_authorized_reply({access, Key}, {ok, _, _} = Result, State, Deadline) ->
    check_live_reply(Key, Result, State, Deadline);
check_authorized_reply(_, Result, State, _) -> {Result, State}.
check_live_reply(Key, Result, State, Deadline) ->
    case live(Key, maps:get(now, State), State) of
        {ok, _, Next} -> {Result, Next};
        {missing, Next} ->
            case persist(Next, Deadline) of
                {ok, Final} -> {{error, unauthorized}, Final};
                {error, Failed} -> {{error, unavailable}, Failed}
            end
    end.
-doc false.
handle_cast(_, State) -> {noreply, State}.
-doc false.
handle_info({complete, Ref, Result}, State) ->
    case maps:find(Ref, maps:get(jobs, State)) of
        %% Retired jobs cannot install a late provider result.
        error -> {noreply, State};
        {ok, Job} ->
            case mono_ms() < maps:get(deadline, Job) of
                true ->
                    Finished = finish_job(Ref, State),
                    Current = advance(Finished),
                    Completed = complete(Job, Result, Current),
                    {noreply, Completed};
                false -> {noreply, fail_job(Ref, State)}
            end
    end;
handle_info({timeout, Timer, {waiter, Ref}}, #{jobs := Jobs} = State) ->
    case maps:find(Ref, Jobs) of
        error -> {noreply, State};
        {ok, #{waiters := Waiters} = Job} ->
            case lists:keytake(Timer, 3, Waiters) of
                {value, {From, _, Timer}, Rest} ->
                    reply_to(From, {error, unavailable}),
                    {noreply, State#{jobs => Jobs#{Ref => Job#{waiters => Rest}}}};
                false -> {noreply, State}
            end
    end;
handle_info({deadline, Ref}, State) -> {noreply, fail_job(Ref, State)};
handle_info({'DOWN', Monitor, process, _, _}, State) ->
    case maps:find(Monitor, maps:get(monitors, State)) of
        {ok, Ref} -> {noreply, fail_job(Ref, State)};
        error -> {noreply, State}
    end;
handle_info(cleanup, #{unavailable := false} = State) ->
    Clean = cleanup(advance(State), 128),
    {_, Next} = flush_changes(Clean, mono_ms() + ?REQUEST_MS),
    schedule(Next),
    {noreply, Next};
handle_info(_, State) -> {noreply, State}.
-doc false.
terminate(_, #{jobs := Jobs}) ->
    maps:foreach(fun(_, #{pid := Pid}) -> exit(Pid, kill) end, Jobs),
    ok.
-doc false.
format_status(Status) -> maps:map(fun(_, _) -> redacted end, Status).
schedule(#{cleanup_interval_ms := Interval}) -> erlang:send_after(Interval, self(), cleanup).

operate({establish, Email, Password}, From, Deadline, _, State) ->
    case capacity(State) of
        false -> {reply, {error, unavailable}, State};
        true ->
            Client = maps:get(client, State),
            Work = fun() -> verified(Client, zev_supabase_auth:sign_in(Client, Email, Password)) end,
            {_, Started} = start_job(establish, undefined, From, Deadline, Work, State),
            {noreply, Started}
    end;
operate({context, Key}, From, Deadline, Now, State) ->
    Client = maps:get(client, State),
    case operate({access, Key}, {context, Client, From}, Deadline, Now, State) of
        {reply, Result, Next} -> {reply, context_result(Client, Result), Next};
        Pending -> Pending
    end;
operate({access, Key}, From, Deadline, Now, State) ->
    case live(Key, Now, State) of
        {missing, Next} -> {reply, {error, unauthorized}, Next};
        {ok, #{pending := Ref}, Next} ->
            join_refresh(Ref, From, Deadline, Next);
        {ok, #{tokens := Tokens, user := User} = Row, Next} ->
            case maps:get(~"expires_at", Tokens) * 1000 > Now + 30000 of
                true ->
                    Touched = touch(Key, Row, Now, Next),
                    {reply, {ok, User, maps:get(~"access_token", Tokens)}, Touched};
                false -> begin_refresh(Key, Row, From, Deadline, Next)
            end
    end;
operate({revoke, Key, Handle}, From, Deadline, Now, State) ->
    Auxiliary = revoke_auxiliary(Handle, Deadline, State),
    operate({revoke, Key}, From, Deadline, Now, Auxiliary);
operate({Kind, Key}, From, Deadline, Now, State) when Kind =:= logout; Kind =:= revoke ->
    case live(Key, Now, State) of
        {missing, Next} -> {reply, ok, Next};
        {ok, #{tokens := Tokens, user := User}, Next} ->
            Revoked = remove(Key, Next),
            case persist(Revoked, Deadline) of
                {error, Failed} -> {reply, {error, unavailable}, Failed};
                {ok, Durable} -> begin_logout(Kind, Tokens, User, From, Deadline, Durable)
            end
    end;
operate({sign_up, Email, Password, Redirect}, From, Deadline, Now, State) ->
    begin_flow(signup, {Email, Password, Redirect}, From, Deadline, Now, State);
operate({recover, Email, Redirect}, From, Deadline, Now, State) ->
    begin_flow(recovery, {Email, Redirect}, From, Deadline, Now, State);
operate({confirm, Flow, Code}, From, Deadline, Now, #{flows := Flows} = State) ->
    case maps:take(Flow, Flows) of
        {#{deadline := Expiry, verifier := Verifier, kind := Kind}, Rest} when Now < Expiry ->
            %% Consume before exchange, even when network outcome is uncertain.
            Client = maps:get(client, State),
            Work = fun() -> verified(Client, zev_supabase_auth:exchange_code(Client, Code, Verifier)) end,
            Consumed = State#{flows => Rest},
            {Ref, Started} = start_job({confirm, Kind}, undefined, From, Deadline, Work, Consumed),
            Pending = annotate_job(Ref, #{flow_deadline => Expiry, flow_handle => Flow}, Started),
            {noreply, Pending};
        _ -> {reply, {error, unauthorized}, State#{flows => maps:remove(Flow, Flows)}}
    end;
operate({reset_password, Handle, Password}, From, Deadline, Now, #{recoveries := Recoveries} = State) ->
    case maps:take(Handle, Recoveries) of
        {#{deadline := Expiry, user := User} = Recovery, Rest} when Now < Expiry ->
            case is_map_key(string:lowercase(User), resetting(State)) of
                true -> {reply, {error, unavailable}, State};
                false -> begin_reset(Handle, Recovery, Password, From, Deadline, State#{recoveries => Rest})
            end;
        _ -> {reply, {error, unauthorized}, State#{recoveries => maps:remove(Handle, Recoveries)}}
    end;
operate(_, _, _, _, State) -> {reply, {error, unauthorized}, State}.

begin_reset(Handle, #{user := User, tokens := Tokens} = Recovery, Password, From, Deadline, State) ->
    %% Retire local logins before sending a possibly successful password update.
    Revoked = invalidate_user(User, State),
    case persist(Revoked, Deadline) of
        {error, Failed} -> {reply, {error, unavailable}, Failed};
        {ok, Durable} ->
            Client = maps:get(client, Durable),
            Work = fun() -> reset_remote(Client, Tokens, User, Password) end,
            {Ref, Started} = start_job(reset, undefined, From, Deadline, Work, Durable),
            Pending = annotate_job(Ref, #{recovery_handle => Handle, recovery => Recovery}, Started),
            {noreply, Pending}
    end.

join_refresh(Ref, From, Deadline, #{jobs := Jobs} = State) ->
    Job = maps:get(Ref, Jobs),
    Waiters = maps:get(waiters, Job),
    case length(Waiters) < 100 of
        true ->
            Waiting = Job#{waiters => [waiter(Ref, From, Deadline, maps:get(deadline, Job)) | Waiters]},
            {noreply, State#{jobs => Jobs#{Ref => Waiting}}};
        false -> {reply, {error, unavailable}, State}
    end.

begin_refresh(Key, #{tokens := Tokens} = Row, From, Deadline, State) ->
    %% The persisted intent has no tokens; sync it before remote token consumption.
    IntentRow = Row#{status => refreshing},
    Intent = insert(Key, IntentRow, State),
    case persist(Intent, Deadline, fun() -> State end) of
        {error, Failed} -> {reply, {error, unavailable}, Failed};
        {ok, Durable} ->
            Client = maps:get(client, Durable),
            Work = fun() ->
                verified(Client, zev_supabase_auth:refresh(Client, maps:get(~"refresh_token", Tokens)))
            end,
            {Ref, Started} = start_job(refresh, Key, From, Deadline, Work, Durable),
            %% The job reference is local and does not change the durable intent.
            Rows = maps:get(rows, Started),
            {noreply, Started#{rows => Rows#{Key => IntentRow#{pending => Ref}}}}
    end.

begin_logout(Kind, Tokens, User, From, Deadline, State) ->
    %% Local revocation is already durable; revoke does not wait for the provider.
    case map_size(maps:get(jobs, State)) < maps:get(max_sessions, State) of
        false ->
            Result = case Kind of revoke -> ok; logout -> {error, unavailable} end,
            {reply, Result, State};
        true ->
            Client = maps:get(client, State),
            Work = fun() -> remote_logout(Client, Tokens, User) end,
            Waiter = case Kind of revoke -> none; logout -> From end,
            {_, Started} = start_job(logout, undefined, Waiter, Deadline, Work, State),
            case Kind of
                revoke -> {reply, ok, Started};
                logout -> {noreply, Started}
            end
    end.

revoke_auxiliary(Handle, Deadline, #{flows := Flows, recoveries := Recoveries} = State) ->
    Retired = State#{flows => maps:remove(Handle, Flows), recoveries => maps:remove(Handle, Recoveries)},
    Cancelled = maps:fold(fun(Ref, Job, Acc) ->
        case is_binary(Handle) andalso maps:get(flow_handle, Job, undefined) =:= Handle of
            true ->
                reply(Job, {error, unauthorized}),
                finish_job(Ref, Acc);
            false ->
                case is_binary(Handle) andalso maps:get(recovery_handle, Job, undefined) =:= Handle of
                    %% Let an in-flight password update finish, but never restore its handle.
                    true -> annotate_job(Ref, #{revoked => true}, Acc);
                    false -> Acc
                end
        end
    end, Retired, maps:get(jobs, Retired)),
    case maps:find(Handle, Recoveries) of
        {ok, #{tokens := Tokens, user := User}} ->
            Client = maps:get(client, Cancelled),
            Work = fun() -> remote_logout(Client, Tokens, User) end,
            {_, Started} = start_job(logout, undefined, none, Deadline, Work, Cancelled),
            Started;
        error -> Cancelled
    end.

begin_flow(Kind, Args, From, Deadline, Now, State) ->
    case capacity(State) andalso flow_capacity(State) of
        false -> {reply, {error, unavailable}, State};
        true ->
            Client = maps:get(client, State),
            Verifier = base64url(crypto:strong_rand_bytes(32)),
            Challenge = base64url(crypto:hash(sha256, Verifier)),
            Work = case {Kind, Args} of
                {signup, {Email, Password, Redirect}} ->
                    fun() -> zev_supabase_auth:sign_up(Client, Email, Password, Redirect, Challenge) end;
                {recovery, {Email, Redirect}} ->
                    fun() -> zev_supabase_auth:recover(Client, Email, Redirect, Challenge) end
            end,
            {Ref, Started} = start_job(begin_flow, undefined, From, Deadline, Work, State),
            Flow = #{kind => Kind, verifier => Verifier, deadline => Now + ?FLOW_MS},
            Pending = annotate_job(Ref, #{flow => Flow}, Started),
            {noreply, Pending}
    end.
base64url(Bytes) ->
    binary:replace(binary:replace(binary:replace(base64:encode(Bytes), ~"+", ~"-", [global]),
        ~"/", ~"_", [global]), ~"=", <<>>, [global]).
annotate_job(Ref, Extra, #{jobs := Jobs} = State) ->
    Job = maps:merge(maps:get(Ref, Jobs), Extra),
    State#{jobs => Jobs#{Ref => Job}}.
resetting(#{jobs := Jobs}) ->
    #{string:lowercase(User) => true ||
        #{kind := reset, recovery := #{user := User}} <- maps:values(Jobs)}.
capacity(#{rows := Rows, jobs := Jobs, flows := Flows, recoveries := Recoveries, max_sessions := Max}) ->
    map_size(Rows) + map_size(Jobs) + map_size(Flows) + map_size(Recoveries) < Max.
flow_capacity(#{jobs := Jobs, flows := Flows, recoveries := Recoveries, max_sessions := Max}) ->
    Pending = maps:fold(fun
        (_, #{kind := Kind}, Acc) when Kind =:= begin_flow; Kind =:= reset -> Acc + 1;
        (_, #{kind := {confirm, _}}, Acc) -> Acc + 1;
        (_, _, Acc) -> Acc
    end, 0, Jobs),
    Pending + map_size(Flows) + map_size(Recoveries) < (Max + 1) div 2.

%% Only the provider can identify the account. Serialize admission here
%% after verification, including sign-ups, without evicting older sessions.
account_capacity(User, #{user_counts := Counts, max_sessions_per_user := Max}) ->
    maps:get(string:lowercase(User), Counts, 0) < Max.

verified(Client, {ok, Tokens}) ->
    case valid_tokens(Tokens) of
        true ->
            case zev_supabase_auth:user(Client, maps:get(~"access_token", Tokens)) of
                {ok, User} -> {ok, Tokens, User};
                Error -> Error
            end;
        false -> {error, unavailable}
    end;
verified(_, Error) -> Error.
remote_logout(Client, Tokens, User) ->
    case maps:get(~"expires_at", Tokens) > erlang:system_time(second) + 30 of
        true -> zev_supabase_auth:sign_out(Client, maps:get(~"access_token", Tokens));
        false ->
            case verified(Client, zev_supabase_auth:refresh(Client, maps:get(~"refresh_token", Tokens))) of
                {ok, Fresh, User} -> zev_supabase_auth:sign_out(Client, maps:get(~"access_token", Fresh));
                _ -> {error, unavailable}
            end
    end.
reset_remote(Client, Tokens, User, Password) ->
    %% Recovery is restricted, but Auth may require a fresh JWT for the update.
    Checked = case maps:get(~"expires_at", Tokens) > erlang:system_time(second) + 30 of
        true -> verified(Client, {ok, Tokens});
        false -> verified(Client, zev_supabase_auth:refresh(Client, maps:get(~"refresh_token", Tokens)))
    end,
    case Checked of
        {ok, Fresh, User} ->
            Result = zev_supabase_auth:update_password(Client, maps:get(~"access_token", Fresh), Password),
            case Result of
                {error, rejected} -> {rejected, Fresh};
                _ ->
                    _ = remote_logout(Client, Fresh, User),
                    Result
            end;
        _ -> {error, unavailable}
    end.

waiter(Ref, From, Deadline, JobDeadline) ->
    Timer = case Deadline < JobDeadline of
        true -> erlang:start_timer(max(0, Deadline - mono_ms()), self(), {waiter, Ref});
        false -> undefined
    end,
    {From, Deadline, Timer}.

start_job(Kind, Handle, From, CallerDeadline, Work, State) ->
    Ref = make_ref(),
    Deadline = case Kind of
        refresh -> mono_ms() + maps:get(refresh_timeout_ms, State);
        _ -> CallerDeadline
    end,
    Parent = self(),
    {Pid, Monitor} = spawn_opt(fun() ->
        process_flag(sensitive, true),
        Result = try Work() catch _:_ -> {error, unavailable} end,
        Parent ! {complete, Ref, Result}
    end, [link, monitor]),
    Timer = erlang:send_after(max(0, Deadline - mono_ms()), self(), {deadline, Ref}),
    Waiters = case From of none -> []; _ -> [waiter(Ref, From, CallerDeadline, Deadline)] end,
    Job = #{kind => Kind, handle => Handle, pid => Pid, monitor => Monitor,
        timer => Timer, deadline => Deadline, waiters => Waiters},
    #{jobs := Jobs, monitors := Monitors} = State,
    %% Keep the overlap on the job even if the reset finishes first.
    Pending = case Kind of
        establish -> Job#{blocked => resetting(State)};
        {confirm, _} -> Job#{blocked => resetting(State)};
        _ -> Job
    end,
    {Ref, State#{jobs => Jobs#{Ref => Pending}, monitors => Monitors#{Monitor => Ref}}}.
finish_job(Ref, #{jobs := Jobs, monitors := Monitors} = State) ->
    {#{pid := Pid, monitor := Monitor, timer := Timer}, Rest} = maps:take(Ref, Jobs),
    erlang:cancel_timer(Timer),
    erlang:demonitor(Monitor, [flush]),
    unlink(Pid),
    exit(Pid, kill),
    State#{jobs => Rest, monitors => maps:remove(Monitor, Monitors)}.
fail_job(Ref, State) ->
    case maps:find(Ref, maps:get(jobs, State)) of
        error -> State;
        {ok, Job} ->
            Finished = finish_job(Ref, State),
            Current = advance(Finished),
            complete(Job, {error, unavailable}, Current)
    end.
complete(#{blocked := Blocked} = Job, {ok, _, User} = Result, State) ->
    case is_map_key(string:lowercase(User), Blocked) of
        true ->
            reply(Job, {error, unavailable}),
            State;
        false -> complete(maps:remove(blocked, Job), Result, State)
    end;
complete(#{kind := establish} = Job, {ok, Tokens, User}, State) ->
    establish_result(Job, Tokens, User, State, normal);
complete(#{kind := {confirm, signup}, flow_deadline := Expiry} = Job, {ok, Tokens, User}, State) ->
    case maps:get(now, State) < Expiry of
        true -> establish_result(Job, Tokens, User, State, signup);
        false ->
            reply(Job, {error, unauthorized}),
            State
    end;
complete(#{kind := {confirm, recovery}, flow_deadline := Expiry} = Job, {ok, Tokens, User}, State) ->
    Now = maps:get(now, State),
    case Now < Expiry of
        true ->
            Handle = new_handle(),
            Recovery = #{tokens => Tokens, user => User, deadline => min(Expiry, Now + ?FLOW_MS)},
            reply(Job, {ok, recovery, Handle}),
            State#{recoveries => (maps:get(recoveries, State))#{Handle => Recovery}};
        false ->
            reply(Job, {error, unauthorized}),
            State
    end;
complete(#{kind := begin_flow, flow := Flow} = Job, ok, State) ->
    Handle = new_handle(),
    reply(Job, {ok, Handle}),
    State#{flows => (maps:get(flows, State))#{Handle => Flow}};
complete(#{kind := begin_flow} = Job, {error, rejected}, State) ->
    reply(Job, {error, rejected}),
    State;
complete(#{kind := refresh, handle := Key} = Job, {ok, Tokens, User}, State) ->
    case live(Key, maps:get(now, State), State) of
        {ok, #{user := User} = Row, Next} ->
            Updated = maps:remove(pending, Row#{tokens => Tokens, status => ready}),
            Refreshed = touch(Key, Updated, maps:get(now, Next), Next),
            commit_reply(Job, {ok, User, maps:get(~"access_token", Tokens)}, Refreshed);
        {missing, Next} -> commit_reply(Job, {error, unauthorized}, Next);
        {ok, _, Next} ->
            Removed = remove(Key, Next),
            commit_reply(Job, {error, unauthorized}, Removed)
    end;
complete(#{kind := refresh, handle := Key} = Job, Error, State) ->
    logger:warning(#{event => supabase_sessions_refresh_failed}),
    Removed = remove(Key, State),
    commit_reply(Job, safe_error(Error), Removed);
complete(#{kind := reset, recovery_handle := Handle, recovery := Recovery} = Job, {rejected, Fresh}, State) ->
    %% Only a definite rejection can restore recovery, with its original expiry.
    Attempts = maps:get(attempts, Recovery, 0) + 1,
    case Attempts < 3 andalso not maps:get(revoked, Job, false)
            andalso maps:get(now, State) < maps:get(deadline, Recovery) of
        true ->
            reply(Job, {error, rejected}),
            State#{recoveries => (maps:get(recoveries, State))#{Handle => Recovery#{tokens => Fresh, attempts => Attempts}}};
        false ->
            reply(Job, {error, unauthorized}),
            State
    end;
complete(#{kind := reset} = Job, Result, State) ->
    Reply = case Result of ok -> ok; _ -> safe_error(Result) end,
    reply(Job, Reply),
    State;
complete(#{kind := logout} = Job, Result, State) ->
    Reply = case Result of ok -> ok; _ -> {error, unavailable} end,
    reply(Job, Reply),
    State;
complete(Job, Error, State) ->
    reply(Job, safe_error(Error)),
    State.

establish_result(Job, Tokens, User, State, Kind) ->
    case account_capacity(User, State) of
        true -> install_login(Job, Tokens, User, State, Kind);
        false -> reply(Job, {error, unavailable}), State
    end.

install_login(Job, Tokens, User, State, Kind) ->
    Now = maps:get(now, State),
    Handle = new_handle(),
    Row = #{tokens => Tokens, user => User, born => Now, status => ready,
        absolute_deadline => Now + maps:get(absolute_timeout_ms, State),
        deadline => Now + min(maps:get(idle_timeout_ms, State), maps:get(absolute_timeout_ms, State))},
    Result = case Kind of normal -> {ok, Handle, User}; signup -> {ok, signup, Handle, User} end,
    Inserted = insert(handle_key(Handle), Row, State),
    commit_reply(Job, Result, Inserted, State).
commit_reply(Job, Result, State) ->
    commit_reply(Job, Result, State, State).
commit_reply(Job, Result, State, Before) ->
    %% A successful credential reply must follow its durable commit and expiry check.
    Deadline = maps:get(deadline, Job),
    %% A refresh may already have consumed the old tokens. Discard both
    %% generations if the replacement cannot be committed in time.
    OnExpiry = fun() ->
        case Job of
            #{kind := refresh, handle := Key} -> remove(Key, State);
            _ -> Before
        end
    end,
    case persist(State, Deadline, OnExpiry) of
        {ok, Durable} ->
            {Checked, Final} = check_job_reply(Job, Result, Durable, Deadline),
            reply(Job, Checked),
            Final;
        {error, Failed} ->
            reply(Job, {error, unavailable}),
            Failed
    end.
check_job_reply(#{kind := refresh, handle := Key}, {ok, _, _} = Result, State, Deadline) ->
    check_live_reply(Key, Result, State, Deadline);
check_job_reply(#{kind := establish}, {ok, Handle, _} = Result, State, Deadline) ->
    check_live_reply(handle_key(Handle), Result, State, Deadline);
check_job_reply(#{kind := {confirm, signup}}, {ok, signup, Handle, _} = Result, State, Deadline) ->
    check_live_reply(handle_key(Handle), Result, State, Deadline);
check_job_reply(_, Result, State, _) -> {Result, State}.
safe_error({error, unauthorized}) -> {error, unauthorized};
safe_error(_) -> {error, unavailable}.
reply(#{waiters := Waiters}, Result) ->
    Now = mono_ms(),
    lists:foreach(fun({From, Deadline, Timer}) ->
        case Timer of undefined -> ok; _ -> erlang:cancel_timer(Timer) end,
        Reply = case Now < Deadline of true -> Result; false -> {error, unavailable} end,
        reply_to(From, Reply)
    end, Waiters).
reply_to({context, Client, From}, Result) -> gen_server:reply(From, context_result(Client, Result));
reply_to(From, Result) -> gen_server:reply(From, Result).
context_result(Client, {ok, User, Token}) ->
    try {ok, zev_supabase_context:verified(Client, User, Token)} catch _:_ -> {error, unavailable} end;
context_result(_, Error) -> Error.

live(Key, Now, #{rows := Rows} = State) ->
    case maps:find(Key, Rows) of
        {ok, #{deadline := Deadline} = Row} when Now < Deadline -> {ok, Row, State};
        {ok, _} -> {missing, remove(Key, State)};
        error -> {missing, State}
    end.
touch(Key, #{absolute_deadline := Absolute} = Row, Now, State) ->
    Deadline = min(Now + maps:get(idle_timeout_ms, State), Absolute),
    insert(Key, Row#{deadline => Deadline}, State).
insert(Key, #{deadline := Deadline, user := User} = Row, State) ->
    #{rows := Rows, expiry := Tree, dirty := Dirty, user_counts := Counts} = erase_row(Key, State),
    Subject = string:lowercase(User),
    State#{user_counts => Counts#{Subject => maps:get(Subject, Counts, 0) + 1},
        rows => Rows#{Key => Row},
        expiry => gb_trees:insert({Deadline, Key}, true, Tree),
        dirty => Dirty#{Key => stored_row(Row)}}.
stored_row(#{status := refreshing} = Row) -> maps:without([tokens, pending], Row);
stored_row(Row) -> maps:remove(pending, Row).
erase_row(Key, #{rows := Rows, expiry := Tree, user_counts := Counts} = State) ->
    case maps:take(Key, Rows) of
        error -> State;
        {#{deadline := Deadline, user := User}, Rest} ->
            Subject = string:lowercase(User),
            Updated = case maps:get(Subject, Counts) of
                1 -> maps:remove(Subject, Counts);
                Count -> Counts#{Subject => Count - 1}
            end,
            State#{rows => Rest, user_counts => Updated, expiry => gb_trees:delete({Deadline, Key}, Tree)}
    end.
remove(Key, State) ->
    Removed = case maps:find(Key, maps:get(rows, State)) of
        {ok, #{pending := Ref}} ->
            case maps:find(Ref, maps:get(jobs, State)) of
                {ok, Job} ->
                    reply(Job, {error, unauthorized}),
                    Cancelled = finish_job(Ref, State),
                    erase_row(Key, Cancelled);
                error -> erase_row(Key, State)
            end;
        _ -> erase_row(Key, State)
    end,
    Dirty = maps:get(dirty, Removed),
    Removed#{dirty => Dirty#{Key => deleted}}.
invalidate_user(User, State) ->
    Subject = string:lowercase(User),
    Revoked = maps:fold(fun(Key, Row, Acc) ->
        case string:lowercase(maps:get(user, Row)) of
            Subject -> remove(Key, Acc);
            _ -> Acc
        end
    end, State, maps:get(rows, State)),
    %% Identity is unknown until the provider replies. Remember this account
    %% on older sign-ins and confirmations without interrupting other users.
    Jobs = maps:map(fun
        (_, #{blocked := Blocked} = Job) -> Job#{blocked => Blocked#{Subject => true}};
        (_, Job) -> Job
    end, maps:get(jobs, Revoked)),
    Revoked#{jobs => Jobs}.
cleanup(State, 0) -> cleanup_flows(State);
cleanup(#{expiry := Tree, now := Now} = State, Budget) ->
    case gb_trees:is_empty(Tree) of
        true -> cleanup_flows(State);
        false ->
            case gb_trees:smallest(Tree) of
                {{Deadline, Key}, _} when Deadline =< Now ->
                    Removed = remove(Key, State),
                    cleanup(Removed, Budget - 1);
                _ -> cleanup_flows(State)
            end
    end.
cleanup_flows(#{now := Now, flows := Flows, recoveries := Recoveries} = State) ->
    Live = fun(_, #{deadline := Deadline}) -> Now < Deadline end,
    State#{flows => maps:filter(Live, Flows), recoveries => maps:filter(Live, Recoveries)}.
advance(#{clock := Clock} = State) ->
    {Wall, Mono} = zev_supabase_sessions_clock:sample(),
    {Now, NextClock} = zev_supabase_sessions_clock:advance(Clock, Wall, Mono),
    State#{clock => NextClock, now => Now}.
%% Preserve the sync barrier for writes, startup and refresh intents.
%% A clean preflight or timer tick has no state to acknowledge.
flush_changes(State, Deadline) -> flush_changes(State, Deadline, fun() -> State end).
flush_changes(#{unavailable := false, dirty := Dirty} = State, _, _) when map_size(Dirty) =:= 0 ->
    {ok, State};
flush_changes(State, Deadline, OnExpiry) -> persist(State, Deadline, OnExpiry).

persist(State, Deadline) -> persist(State, Deadline, fun() -> State end).
persist(#{unavailable := true} = State, _, _) -> {error, State};
persist(#{store := memory} = State, _, _) -> {ok, State#{dirty => #{}}};
persist(#{store := {mnesia, Store}, dirty := Dirty, clock := Clock} = State, Deadline, OnExpiry) ->
    case zev_supabase_sessions_mnesia:commit(Store, Dirty, Clock, Deadline) of
        {ok, NextClock} -> {ok, advance(State#{dirty => #{}, clock => NextClock})};
        {error, expired} -> {error, OnExpiry()};
        {error, unavailable} -> {error, poison(State)}
    end.
poison(#{jobs := Jobs} = State) ->
    %% Commit may have succeeded before its acknowledgement failed. Keep the
    %% authority unavailable until restart; neither old tokens nor jobs may retry.
    logger:error(#{event => supabase_sessions_disabled, reason => storage_unavailable}),
    Stopped = maps:fold(fun(Ref, Job, Acc) ->
        reply(Job, {error, unavailable}),
        finish_job(Ref, Acc)
    end, State, Jobs),
    Stopped#{unavailable => true, flows => #{}, recoveries => #{}}.
