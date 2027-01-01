%% A present adapter in a broken release. Each failure hands the settings to
%% the place a crash would expose them: an undefined driver call, an
%% exception reason, an exit and an unexpected reply.
-module(zev_no_driver).
-moduledoc false.
-compile(warn_missing_doc).
-export([open/1, close/1, plan/2]).

-doc false.
open(#{fail := Mode, notify := Pid} = Settings) ->
    Pid ! {opening, Mode},
    case Mode of
        driver -> zev_absent_driver:connect(Settings);
        error -> error({badmatch, Settings});
        exit -> exit(Settings);
        reply -> {unexpected, Settings};
        plan -> {ok, connected}
    end.

-doc false.
close(connected) -> ok.

-doc false.
plan(connected, _) -> error(plan_failed).
