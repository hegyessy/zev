%% Shared, OTP-only inspection of the app's trusted rebar configuration, and
%% the one way the CLI asks Git about a dependency's repository.
-module(zev_cli_deps).
-moduledoc false.
-compile(warn_missing_doc).
-export([read_config/1, read_config/2, inspect/1, inspect/2, inspect_setup/2, semver/1, compare/2, is_zev/1, framework_dep/1,
    dependency/3, git/4, command/5]).

read_config(Root) -> read_config(Root, #{}).
read_config(Root, Overrides) ->
    {ok, Cwd} = file:get_cwd(),
    try
        ok = file:set_cwd(Root),
        Base = source("rebar.config", Overrides),
        Terms = consult(Base),
        Result = case source("rebar.config.script", Overrides) of
            missing -> Terms;
            Script ->
                %% rebar_config:consult_and_eval/2 passes its script filename and
                %% the consulted terms to file:script/2. Root config is relative.
                Bindings = erl_eval:add_binding('SCRIPT', "rebar.config.script",
                    erl_eval:add_binding('CONFIG', Terms, erl_eval:new_bindings())),
                {Value, _} = lists:foldl(fun(Form, {_, Bs}) ->
                    {ok, Exprs} = erl_parse:parse_exprs(Form),
                    {value, V, Next} = erl_eval:exprs(Exprs, Bs), {V, Next}
                end, {undefined, Bindings}, forms(Script)),
                case is_list(Value) of true -> Value; false -> [Value] end
        end,
        {ok, Result}
    catch Class:Reason -> {error, lists:flatten(io_lib:format(
        "Cannot read rebar.config or evaluate trusted rebar.config.script (~p:~p). Fix the configuration first.",
        [Class, Reason]))}
    after ok = file:set_cwd(Cwd) end.

source(Name, Overrides) ->
    case maps:find(Name, Overrides) of
        {ok, Value} -> Value;
        error -> case file:read_file(Name) of
            {ok, Data} -> Data;
            {error, enoent} when Name =:= "rebar.config.script" -> missing;
            {error, Why} -> error({Name, Why})
        end
    end.
consult(Data) -> [begin {ok, Term} = erl_parse:parse_term(Form), Term end || Form <- forms(Data)].
forms(Data) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Data)),
    split_forms(Tokens, [], []).
split_forms([], [], Acc) -> lists:reverse(Acc);
split_forms([{dot, _} = Dot | Rest], Current, Acc) ->
    split_forms(Rest, [], [lists:reverse([Dot | Current]) | Acc]);
split_forms([T | Rest], Current, Acc) -> split_forms(Rest, [T | Current], Acc).

inspect(Root) -> inspect(Root, #{}).
inspect(Root, Overrides) -> inspect(Root, Overrides, release).
inspect_setup(Root, Overrides) -> inspect(Root, Overrides, setup).
inspect(Root, Overrides, Policy) ->
    case read_config(Root, Overrides) of
        {error, _} = Error -> Error;
        {ok, Config} ->
            try
                false = proplists:is_defined(project_app_dirs, Config),
                check_profiles(Config),
                Deps = [pin(D, Policy) || D <- proplists:get_value(deps, Config, []), framework_dep(D)],
                case Deps of [] -> throw("No direct Ze'ev dependencies found. Add release dependencies first."); _ -> ok end,
                Names = [maps:get(name, D) || D <- Deps],
                case length(Names) =:= length(lists:usort(Names)) of
                    true -> ok; false -> throw("Duplicate Ze'ev declarations; keep one direct entry per package.") end,
                case lists:usort([maps:get(url, D) || D <- Deps]) of
                    [_] -> {ok, #{config => Config, deps => Deps}};
                    [registry | _] -> throw("Ze'ev dependencies mix registry versions with Git sources. Use registry versions for every package.");
                    _ -> throw("Ze'ev dependencies use multiple repository URLs. Use one repository or mirror for every package.")
                end
            catch
                error:{badmatch, true} -> {error, "project_app_dirs builds from a framework checkout. Update the checkout with Git instead."};
                throw:Message -> {error, Message};
                error:Why -> {error, lists:flatten(io_lib:format("Invalid dependency configuration: ~p", [Why]))}
            end
    end.
%% Rewriting only the top-level pins would silently leave conflicting versions.
check_profiles(Config) ->
    case [D || {profiles, Profiles} <- Config, {_, Options} <- Profiles,
            {deps, Packages} <- Options, D <- Packages, framework_dep(D)] of
        [] -> ok;
        _ -> throw("Move Ze'ev dependencies from profiles to top-level deps before continuing.")
    end.

dep_name(D) when is_atom(D) -> D;
dep_name(D) when is_tuple(D), tuple_size(D) > 0 -> element(1, D);
dep_name(_) -> undefined.
%% Only packages shipped by this release belong to the coordinated upgrade.
%% Other publishers may use the same prefix.
is_zev(Name) ->
    lists:member(Name, [
        zev, zev_asset_manifest, zev_channels, zev_cli, zev_content, zev_cors, zev_csrf, zev_dev,
        zev_env, zev_files, zev_firestore, zev_frontmatter, zev_html, zev_http, zev_libsql, zev_live,
        zev_markdown, zev_mustache, zev_passkey, zev_postgres, zev_relay, zev_router, zev_session,
        zev_session_mnesia, zev_session_redis, zev_sqlite, zev_static, zev_store, zev_supabase,
        zev_supabase_web, zev_surrealdb, zev_tailwind, zev_tracker, zev_view, zev_web, zev_webauthn,
        zev_websocket]).
%% Framework packages are subdirectories of one repository. A Ze'ev-named
%% package from another repository, such as zev_extra installed by its own tag,
%% is an ordinary dependency that upgrades and optional setup leave alone.
framework_dep({_, {git, _, _}}) -> false;
framework_dep({_, _, {git, _, _}}) -> false;
framework_dep(D) -> is_zev(dep_name(D)).
pin({Name, {git_subdir, Url, {ref, Ref}, Subdir}} = Term, setup)
        when is_atom(Name), is_list(Url), is_list(Ref) ->
    case Subdir =:= "apps/" ++ atom_to_list(Name) andalso
            length(Ref) =:= 40 andalso
            lists:all(fun(C) -> (C >= $0 andalso C =< $9) orelse
                (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F) end, Ref) of
        true -> #{name => Name, url => Url, revision => {ref, Ref}, subdir => Subdir, term => Term};
        false -> throw("Optional setup requires a full 40-hex commit ref and matching apps/ package path.")
    end;
pin({Name, Vsn, Source}, Policy) -> (pin({Name, Source}, Policy))#{term => {Name, Vsn, Source}};
pin(D, setup) ->
    Pin = pin(D),
    Pin#{revision => {tag, maps:get(tag, Pin)}};
pin(D, release) -> pin(D).

pin({Name, {git_subdir, Url, {tag, Tag}, Subdir}} = Term) when is_list(Url), is_list(Tag) ->
    case Subdir =:= "apps/" ++ atom_to_list(Name) andalso semver(Tag) =/= error of
        true -> #{name => Name, url => Url, tag => Tag, subdir => Subdir, term => Term};
        false -> throw(lists:flatten(io_lib:format("~p must use apps/~p and a vMAJOR.MINOR.PATCH[-PRE] release tag. Fix its pin first.", [Name, Name])))
    end;
%% Patch releases are compatible, so the requirement names the oldest one allowed.
pin({Name, "~> " ++ Version} = Term) ->
    case semver("v" ++ Version) of
        {ok, _} -> #{name => Name, url => registry, tag => "v" ++ Version, term => Term};
        error -> throw(lists:flatten(io_lib:format("~p must use a \"~~> MAJOR.MINOR.PATCH[-PRE]\" requirement. Fix its version first.", [Name])))
    end;
pin({Name, Vsn, Source}) -> (pin({Name, Source}))#{term => {Name, Vsn, Source}};
pin(D) -> throw(lists:flatten(io_lib:format(
    "~p is not a release dependency (branch, ref, path, and exact version pins cannot be upgraded). Use a \"~~> VERSION\" requirement or a release tag, or update source with Git.", [dep_name(D)]))).

dependency(Name, registry, {tag, "v" ++ Version}) -> {Name, "~> " ++ Version};
dependency(Name, Url, Revision) -> {Name, {git_subdir, Url, Revision, "apps/" ++ atom_to_list(Name)}}.

semver(Tag) when is_binary(Tag) -> semver(binary_to_list(Tag));
semver(Tag) when is_list(Tag) ->
    Pattern = ~S"^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?\z",
    case re:run(Tag, Pattern, [{capture, all_but_first, list}]) of
        {match, [A, B, C | Rest]} ->
            Pre = case Rest of [] -> []; [""] -> []; [P] -> string:split(P, ".", all) end,
            case lists:all(fun valid_identifier/1, Pre) of
                true -> {ok, {list_to_integer(A), list_to_integer(B), list_to_integer(C), Pre}};
                false -> error
            end;
        _ -> error
    end;
semver(_) -> error.
valid_identifier([$0, _ | _] = S) -> not numeric(S);
valid_identifier(_) -> true.
numeric(S) -> lists:all(fun(C) -> C >= $0 andalso C =< $9 end, S).
compare({A, B, C, P}, {D, E, F, Q}) ->
    case order({A, B, C}, {D, E, F}) of eq -> pre_compare(P, Q); Other -> Other end.
order(A, A) -> eq;
order(A, B) when A < B -> lt;
order(_, _) -> gt.
pre_compare([], []) -> eq;
pre_compare([], _) -> gt;
pre_compare(_, []) -> lt;
pre_compare(A, B) -> identifiers(A, B).
identifiers([], []) -> eq;
identifiers([], _) -> lt;
identifiers(_, []) -> gt;
identifiers([A | As], [B | Bs]) ->
    C = case {numeric(A), numeric(B)} of
        {true, true} -> order(list_to_integer(A), list_to_integer(B));
        {true, false} -> lt;
        {false, true} -> gt;
        _ -> order(A, B)
    end,
    case C of eq -> identifiers(As, Bs); _ -> C end.

%% Git must never wait for a person here. The terminal prompt is off, and the
%% deadline bounds everything else: an unreachable host, an SSH passphrase
%% prompt, or an askpass program that waits. Askpass itself stays as the
%% developer set it, because editors and build servers supply credentials
%% through it without asking anyone. Git still selects its configured SSH
%% command, key and mirrors.
git(Exe, Args, Cwd, Timeout) ->
    Env = [{"GIT_TERMINAL_PROMPT", "0"}, {"GCM_INTERACTIVE", "never"}, {"LC_ALL", "C"}],
    Quiet = ["-c", "credential.interactive=false"],
    case command(Exe, Quiet ++ Args, Cwd, Env, Timeout) of
        {0, Output} -> {ok, Output};
        {timeout, _} -> timeout;
        {_, Output} ->
            %% Git's and SSH's own words for access they could not get unasked.
            %% The output can hold a URL's credentials, so it is only matched.
            Asked = ~S"terminal prompts disabled|could not read (Username|Password)|interactivity has been disabled|Authentication failed|Permission denied[ (,]|returned error: 40[13]",
            case re:run(Output, Asked, [{capture, none}]) of
                match -> credentials;
                nomatch -> failed
            end
    end.

command(Exe, Args, Cwd, Env, Timeout) ->
    try
        Port = open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout,
            {args, Args}, {cd, Cwd}, {env, Env}]),
        collect(Port, [], erlang:monotonic_time(millisecond) + Timeout, 8 * 1024 * 1024)
    catch _:_ -> {error, <<>>} end.
collect(Port, Acc, Deadline, Remaining) ->
    %% A busy sender can always win a receive with an expired after clause.
    case Deadline - erlang:monotonic_time(millisecond) of
        Left when Left > 0 ->
            receive
                {Port, {data, Data}} when byte_size(Data) =< Remaining ->
                    collect(Port, [Data | Acc], Deadline, Remaining - byte_size(Data));
                {Port, {data, _}} -> abort(Port, error);
                {Port, {exit_status, Status}} -> {Status, iolist_to_binary(lists:reverse(Acc))}
            after Left -> abort(Port, timeout)
            end;
        _ -> abort(Port, timeout)
    end.

abort(Port, Reason) ->
    %% The executable port starts a separate Unix process group. A blocked
    %% SSH helper may keep the pipe open even when Git itself is killed.
    case erlang:port_info(Port, os_pid) of
        {os_pid, Pid} when Pid > 1 -> terminate(Pid);
        _ -> ok
    end,
    try port_close(Port) catch error:badarg -> ok end,
    {Reason, <<>>}.

terminate(Pid) ->
    Id = integer_to_list(Pid),
    {Exe, Args} = case os:type() of
        {win32, _} -> {os:find_executable("taskkill"), ["/PID", Id, "/T", "/F"]};
        _ -> {os:find_executable("kill"), ["-KILL", "-" ++ Id]}
    end,
    try open_port({spawn_executable, Exe}, [binary, exit_status, stderr_to_stdout, {args, Args}]) of
        P ->
            receive {P, {exit_status, _}} -> ok
            after 1000 -> catch port_close(P)
            end,
            receive {P, {data, _}} -> ok after 0 -> ok end
    catch error:_ -> ok end.
