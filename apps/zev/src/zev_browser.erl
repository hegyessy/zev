%% Optional convenience assembly. The core does not depend on session packages.
-module(zev_browser).
-moduledoc false.
-compile(warn_missing_doc).
-export([middleware/1, validate/2, children/2, context/2, prepare/2, prepare/3, normalize/1]).

middleware(Options) ->
    zev_options:allowed(Options, [errors], browser),
    Format = maps:get(errors, Options, text),
    zev_options:require(lists:member(Format, [text, json]), browser, errors, expected_text_or_json),
    fun(Ctx, Next) ->
        case maps:find(zev_browser, Ctx) of
            {ok, Pipelines} -> (maps:get(Format, Pipelines))(Ctx, Next);
            error -> error(browser_sessions_required)
        end
    end.

validate(Module, Options) -> _ = prepare(Module, Options), ok.
children(Module, Options) -> maps:get(children, prepare(Module, Options)).
context(Module, Options) -> maps:get(context, prepare(Module, Options)).

pipeline(Session, Csrf, Format) ->
    S = zev_session:middleware(Session#{errors => Format}),
    C = zev_csrf:middleware(Csrf#{errors => Format}),
    fun(Ctx, Next) -> S(Ctx, fun(SessionCtx) -> C(SessionCtx, Next) end) end.

%% Only this explicit declaration opts into the APP_ORIGIN convention.
normalize(#{origin := development} = Options) ->
    Origin = case os:getenv("APP_ORIGIN") of
        false -> development;
        Value -> unicode:characters_to_binary(Value)
    end,
    DefaultHttp = case Origin of <<"https://", _/binary>> -> false; _ -> true end,
    (maps:merge(#{development_http => DefaultHttp}, Options))#{origin => Origin};
normalize(Options) -> Options.

prepare(Module, Options) -> prepare(Module, Options, compile).
prepare(_, false, _) -> #{children => [], context => fun(Ctx, Next) -> Next(Ctx) end};
prepare(Module, Options, Mode) ->
    zev_options:allowed(Options,
        [store, memory, namespace, origin, development_http, same_site, origins, form], sessions),
    lists:foreach(fun available/1, [zev_session, zev_csrf]),
    {Store, Children} = case maps:get(store, Options, memory) of
        memory ->
            available(zev_session_memory),
            Memory = maps:get(memory, Options, #{}),
            zev_options:allowed(Memory, [idle_timeout_ms, absolute_timeout_ms,
                max_sessions, max_data_bytes, cleanup_interval_ms], session_memory),
            Ref = {via, zev_resources, {zev_session, Module}},
            {{zev_session_memory, Ref}, [zev_session_memory:child_spec(Memory#{name => Ref})]};
        {Adapter, _} = Custom when is_atom(Adapter) ->
            zev_options:require(not maps:is_key(memory, Options), sessions, memory, requires_memory_store),
            {Custom, []};
        _ -> error({invalid_option, sessions, store, expected_memory_or_adapter}, [])
    end,
    Session = (maps:with([origin, development_http, same_site], Options))#{
        namespace => maps:get(namespace, Options, atom_to_binary(Module)), store => Store},
    Csrf = maps:with([origins, form], Options),
    #{children => Children, context => prepare_context(Module, Session, Csrf, Mode)}.

prepare_context(Module, #{origin := development} = Session, Csrf, Mode) ->
    %% Eager validation uses a placeholder that never reaches a request or the
    %% public config. Capture the store and options once, before starting workers.
    Context = prepare_context(Module, Session#{origin => ~"http://127.0.0.1"}, Csrf, compile),
    case Mode of
        inspect -> Context;
        compile -> error({invalid_option, sessions, origin, concrete_origin_required});
        {start, Ip} ->
            zev_options:require(application:get_env(zev, development_server, false) =:= true,
                sessions, origin, development_server_required),
            require_loopback(Ip),
            fun(Ctx, Next) ->
                {BoundIp, Port} = zev_cowboy:addr({zev, Module}),
                require_loopback(BoundIp),
                BoundContext = prepare_context(Module,
                    Session#{origin => development_origin(BoundIp, Port)}, Csrf, compile),
                BoundContext(Ctx, Next)
            end
    end;
prepare_context(_, Session, Csrf, _) ->
    Pipelines = maps:from_list([{Format, pipeline(Session, Csrf, Format)} || Format <- [text, json]]),
    fun(Ctx, Next) -> Next(Ctx#{zev_browser => Pipelines}) end.

available(Module) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> ok;
        _ -> error({missing_optional_package, Module}, [])
    end.

require_loopback(Ip) ->
    zev_options:require(Ip =:= {127, 0, 0, 1} orelse Ip =:= {0, 0, 0, 0, 0, 0, 0, 1},
        sessions, origin, development_requires_loopback_listener).

development_origin(Ip, Port) ->
    Host = case tuple_size(Ip) of
        4 -> inet:ntoa(Ip);
        8 -> ["[", inet:ntoa(Ip), "]"]
    end,
    Suffix = case Port of 80 -> []; _ -> [":", integer_to_binary(Port)] end,
    iolist_to_binary(["http://", Host, Suffix]).
