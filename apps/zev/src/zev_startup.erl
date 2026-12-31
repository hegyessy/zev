%% Wrap the listener's start MFA to announce the URL after a successful bind.
-module(zev_startup).
-moduledoc false.
-compile(warn_missing_doc).
-export([start_link/3, url/2, format/1]).

start_link(Module, {M, F, Args}, Enabled) ->
    Result = apply(M, F, Args),
    case Result of
        {ok, _Pid} when Enabled ->
            {Ip, Port} = zev_cowboy:addr({zev, Module}),
            logger:notice(#{event => zev_site_started, application => Module,
                ip => Ip, port => Port, url => url(Ip, Port)},
                #{zev_component => startup, report_cb => fun ?MODULE:format/1});
        _ -> ok
    end,
    Result.

url({0, 0, 0, 0}, Port) -> url({127, 0, 0, 1}, Port);
url({0, 0, 0, 0, 0, 0, 0, 0}, Port) -> url({0, 0, 0, 0, 0, 0, 0, 1}, Port);
url(Ip, Port) ->
    Host = case tuple_size(Ip) of
        4 -> inet:ntoa(Ip);
        8 -> ["[", inet:ntoa(Ip), "]"]
    end,
    iolist_to_binary(["http://", Host, ":", integer_to_binary(Port)]).

format(#{application := Module, url := Url, ip := Ip}) ->
    {"~p is ready at ~ts (bound to ~ts)", [Module, Url, inet:ntoa(Ip)]}.
