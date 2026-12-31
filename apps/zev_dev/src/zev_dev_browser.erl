%% An opt-in overlay: no routes, scripts, or policy changes without the watcher.
-module(zev_dev_browser).
-moduledoc false.
-compile(warn_missing_doc).
-export([enable/2, enable/1, disable/1, overlay/4, inject/4, policy/2]).

enable(Module) -> enable(Module, sse).
enable(Module, Transport) ->
    {ok, Script} = file:read_file(filename:join(code:priv_dir(zev_dev), "reload.js")),
    Token = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Prefix = <<"/_zev/dev/", Token/binary>>,
    Options = #{script => Script, client => <<Prefix/binary, "/client.js">>,
        version_url => <<Prefix/binary, "/version">>, events_url => <<Prefix/binary, "/events">>,
        module => Module, owner => self(), transport => Transport},
    zev_resources:set_overlay(Module, fun(Ctx, App, Version) ->
        overlay(Ctx, App, Version, Options)
    end).
disable(Module) -> zev_resources:clear_overlay(Module).

overlay(#{request := #{path := Path, method := Method}} = Ctx, App, Version,
        #{client := Client, version_url := VersionUrl, script := Script} = Options) ->
    EventsUrl = maps:get(events_url, Options, undefined),
    case Path =:= Client orelse Path =:= VersionUrl orelse Path =:= EventsUrl of
        true when Method =/= <<"GET">>, Method =/= <<"HEAD">> ->
            no_cache(zev_http:header(<<"allow">>, <<"GET, HEAD">>, zev_http:text(405, <<"Method Not Allowed">>)));
        true when Path =:= Client ->
            no_cache(zev_http:response(200, #{<<"content-type">> => <<"text/javascript; charset=utf-8">>}, Script));
        true when Path =:= EventsUrl ->
            #{module := Module, owner := Owner} = Options,
            zev_sse:response([{zev_resources, Module}], fun() ->
                Current = zev_resources:version(Module),
                #{id => Current, event => <<"reload">>, data => Current}
            end, #{authorize => fun() -> is_process_alive(Owner) end});
        true -> no_cache(zev_http:json(#{version => Version}));
        false -> inject(App(Ctx), Method, Version, Options)
    end.

inject(#{headers := Headers, body := Body} = Response, Method, Version, Options) ->
    Type = string:lowercase(maps:get(<<"content-type">>, Headers, <<>>)),
    Eligible = hd(binary:split(Type, <<";">>)) =:= <<"text/html">> andalso
        not maps:is_key(<<"content-encoding">>, Headers) andalso
        not maps:is_key(<<"content-disposition">>, Headers),
    case Eligible of
        false -> Response;
        true ->
            Html = iolist_to_binary(Body),
            case {re:run(Html, ~B/<html(?:\s|>)/, [caseless, {capture, none}]),
                  re:run(Html, ~B#</body\s*>#, [caseless, {capture, first, index}])} of
                {match, {match, [{Offset, _}]}} -> add_script(Response, Html, Offset, Method, Version, Options);
                _ -> Response %% Fragments remain fragments.
            end
    end.

add_script(#{headers := Headers} = Response, Html, Offset, Method, Version, Options) ->
    Nonce = binary:encode_hex(crypto:strong_rand_bytes(16)),
    case policy(maps:get(<<"content-security-policy">>, Headers, undefined), Nonce) of
        unsupported -> Response;
        Policy ->
            Auto = case Method of <<"GET">> -> <<"true">>; <<"HEAD">> -> <<"true">>; _ -> <<"false">> end,
            #{client := Client, version_url := VersionUrl} = Options,
            %% All interpolated values originate here, never from the request.
            Events = maps:get(events_url, Options, <<>>),
            Transport = atom_to_binary(maps:get(transport, Options, polling)),
            Tag = [<<"<script data-events-url=\"">>, Events, <<"\" data-transport=\"">>, Transport,
                <<"\" defer nonce=\"">>, Nonce, <<"\" src=\"">>, Client,
                <<"\" data-version-url=\"">>, VersionUrl, <<"\" data-version=\"">>, Version,
                <<"\" data-auto=\"">>, Auto, <<"\"></script>\n">>],
            <<Before:Offset/binary, After/binary>> = Html,
            H0 = maps:without([<<"etag">>, <<"last-modified">>], Headers),
            H1 = case Policy of undefined -> H0; _ -> H0#{<<"content-security-policy">> => Policy} end,
            no_cache(Response#{headers => H1, body => [Before, Tag, After]})
    end.

no_cache(Response) -> zev_http:header(<<"cache-control">>, <<"no-store">>, Response).

%% Only development responses get a nonce for this script and same-origin polling.
%% Never introduce unsafe-inline/eval or remove unrelated application directives.
policy(undefined, _) -> undefined;
policy(Policy, Nonce) ->
    Parts = [re:split(string:trim(P), ~B/\s+/, [{return, binary}, trim]) ||
        P <- binary:split(Policy, <<";">>, [global]), string:trim(P) =/= <<>>],
    Directives = lists:foldr(fun([K | V], Acc) -> Acc#{string:lowercase(K) => V} end, #{}, Parts),
    case binary:match(Policy, <<",">>) =/= nomatch orelse maps:is_key(<<"sandbox">>, Directives) of
        true -> unsupported;
        false ->
            Default = maps:get(<<"default-src">>, Directives, [<<"*">>]),
            Script = maps:get(<<"script-src-elem">>, Directives,
                maps:get(<<"script-src">>, Directives, Default)),
            Connect = maps:get(<<"connect-src">>, Directives, Default),
            %% script-src-elem does not change event-handler or eval policy.
            ScriptSource = case lists:member(<<"'unsafe-inline'">>, Script) andalso
                not lists:any(fun nonce_or_hash/1, Script) of
                true -> <<"'self'">>; %% Adding a nonce would disable existing inline scripts.
                false -> <<"'nonce-", Nonce/binary, "'">>
            end,
            WithScript = case lists:any(fun(K) -> maps:is_key(K, Directives) end,
                    [<<"script-src-elem">>, <<"script-src">>, <<"default-src">>]) of
                true -> Directives#{<<"script-src-elem">> => add_source(Script, ScriptSource)};
                false -> Directives
            end,
            Updated = case maps:is_key(<<"connect-src">>, Directives) orelse
                    maps:is_key(<<"default-src">>, Directives) of
                true -> WithScript#{<<"connect-src">> => add_source(Connect, <<"'self'">>)};
                false -> WithScript
            end,
            iolist_to_binary(lists:join(<<"; ">>,
                [lists:join(<<" ">>, [K | V]) || {K, V} <- lists:sort(maps:to_list(Updated))]))
    end.
add_source(Sources, Source) -> lists:usort([Source | lists:delete(<<"'none'">>, Sources)]).

nonce_or_hash(<<"'nonce-", _/binary>>) -> true;
nonce_or_hash(<<"'sha256-", _/binary>>) -> true;
nonce_or_hash(<<"'sha384-", _/binary>>) -> true;
nonce_or_hash(<<"'sha512-", _/binary>>) -> true;
nonce_or_hash(_) -> false.
