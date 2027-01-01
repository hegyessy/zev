-module(zev_session_store_tests).
-include_lib("eunit/include/eunit.hrl").
-export([request/2]).

request({Ref, Result}, Operation) ->
    self() ! {Ref, Operation},
    Result().

call_once_test() ->
    Op = {revoke, {~"test", <<0:256>>}},
    lists:foreach(fun({Run, Expected}) ->
        Ref = make_ref(),
        ?assertEqual(Expected, zev_session_store:call(?MODULE, {Ref, Run}, Op)),
        receive {Ref, Op} -> ok after 0 -> error(missing_call) end,
        receive {Ref, _} -> error(unexpected_retry) after 0 -> ok end
    end, [{fun() -> ok end, ok},
          {fun() -> {error, conflict} end, {error, conflict}},
          {fun() -> error(private) end, {error, unavailable}},
          {fun() -> exit(private) end, {error, unavailable}},
          {fun() -> throw(private) end, {error, unavailable}}]).
