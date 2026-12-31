-module(reads).
-moduledoc false.
-behaviour(zev_app).
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([config/0, children/0, routes/0, routes/1, mount/1, handle_event/3, handle_info/2, render/1]).
-define(TIMEOUT, 800).

config() ->
    Port = list_to_integer(os:getenv("PORT", "4496")),
    Origin = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    #{ip => {127,0,0,1}, port => Port, request_log => false, views => false,
      static => #{include => [fun zev_live:assets/0]},
      sessions => #{store => memory, origin => Origin, development_http => true}}.

children() -> [].

routes() -> routes(?MODULE).

routes(Module) ->
    zev_live:components(#{~"search" => Module, ~"report" => Module},
        [{get, Path, [zev:browser()], fun page/1}
            || Path <- [~"/sync", ~"/otp", ~"/helper", ~"/replace", ~"/drain"]]).

page(Ctx) ->
    Tree = ?Html(#{lang => ~"en"}, [
        ?Head([?Meta(#{charset => ~"utf-8"}), ?Title(~"Support desk"),
            ?Style(~"body{font:18px system-ui;margin:4% auto;max-width:42rem;color:#173543;padding:1rem}section{border-top:1px solid #bed4da}form{display:inline-block}input,button{font:inherit;padding:.45rem;margin:.3rem}button{cursor:pointer}p{min-height:2rem}"),
            ?Script(#{src => zev_assets:url(Ctx, ~"zev-live.js"), defer => true}, [])]),
        ?Body([?H1(~"Support desk"),
            ?P(~"Try old then new, or enter fail or timeout to test recovery."),
            [zev_html:raw(zev_live:component(Ctx, K)) || K <- [~"search", ~"report"]]])
    ]),
    zev_http:html(200, zev_html:render(?Document(Tree))).

mount(#{live := #{region := Kind, connected := Connected}, request := #{path := Path}}) ->
    Signal = case Connected of
        true ->
            reads_data:owner(),
            {ok, Ref, _} = zev_events:subscribe([read_access]),
            Ref;
        false -> undefined
    end,
    Base = #{kind => Kind, signal => Signal, status => idle, query => <<>>, value => <<>>,
             access => reads_data:access()},
    Limit = case Kind of ~"search" -> 2; ~"report" -> 1 end,
    {ok, case Path of
        ~"/sync" -> Base#{mode => sync};
        ~"/otp" -> Base#{mode => otp, jobs => [], current => none, pending => none, limit => Limit};
        ~"/helper" -> Base#{mode => helper, slot => latest:new(Limit)};
        ~"/drain" -> Base#{mode => helper, slot => latest:new(drain)};
        ~"/replace" -> Base#{mode => helper, slot => latest:new(1)}
    end}.

handle_event(~"run", #{~"q" := Q}, State) when is_binary(Q), byte_size(Q) =< 240 ->
    case unicode:characters_to_binary(Q, utf8, utf16) of
        Bin when is_binary(Bin), byte_size(Bin) =< 160 -> {ok, submit(Q, State)};
        _ -> {ok, stop(invalid, State)}
    end;
handle_event(~"run", _, State) -> {ok, stop(invalid, State)};
handle_event(~"cancel", _, #{status := loading} = State) -> {ok, stop(cancelled, State)};
handle_event(_, _, State) -> {ok, State}.

submit(Q, State) ->
    case reads_data:access() of
        {_, allowed} = Access ->
            Next = State#{query := Q, status := loading, value := <<>>, access := Access},
            start(Next);
        _ -> stop(denied, State)
    end.

start(#{mode := sync, kind := K, query := Q} = S) ->
    Result = case reads_data:delay(Q) > ?TIMEOUT of
        true -> timer:sleep(?TIMEOUT), timeout;
        false ->
            try {ok, reads_data:read(K, Q)} catch _:_ -> failed end
    end,
    settle(Result, S);
start(#{mode := otp} = S) ->
    fill(S#{current := none, pending := erlang:monotonic_time(millisecond) + ?TIMEOUT});
start(#{mode := helper, slot := Slot} = S) ->
    S#{slot := latest:start(task(S), ?TIMEOUT, Slot)}.

task(#{kind := K, query := Q, access := Access}) ->
    fun() ->
        Access = reads_data:access(),
        reads_data:read(K, Q)
    end.

stop(Status, S) ->
    Cleared = S#{status := Status, value := <<>>},
    case S of
        #{mode := sync} -> Cleared;
        #{mode := otp, jobs := Jobs} ->
            lists:foreach(fun read_guard:cancel/1, Jobs),
            Cleared#{current := none, pending := none};
        #{slot := Slot} -> Cleared#{slot := latest:cancel(Slot)}
    end.

handle_info(zev_events_changed, #{signal := Ref} = S) ->
    ok = zev_events:acknowledge(Ref),
    case permitted(S) of
        true -> {ok, S};
        false -> {ok, stop(denied, S)}
    end;
%% Ordinary OTP. A running job occupies capacity until its own DOWN.
handle_info({'DOWN', Ref, process, Pid, Reason}, #{mode := otp, jobs := Jobs, current := Current} = S) ->
    case lists:keytake(Ref, 2, Jobs) of
        {value, {Pid, Ref}, Rest} when Ref =:= Current ->
            {ok, settle(read_guard:outcome(Reason), S#{jobs := Rest, current := none})};
        {value, {Pid, Ref}, Rest} ->
            reads_data:count(stale),
            {ok, fill(S#{jobs := Rest})};
        _ -> {ok, S}
    end;
handle_info(Message, #{slot := Slot} = S) ->
    case latest:handle_info(Message, Slot) of
        {done, Result, Next} -> {ok, settle(Result, S#{slot := Next})};
        {pending, Next} -> reads_data:count(stale), {ok, S#{slot := Next}};
        ignore -> {ok, S}
    end;
handle_info(_, S) -> {ok, S}.

fill(#{pending := none} = S) -> S;
fill(#{jobs := Jobs, limit := Limit} = S) when length(Jobs) >= Limit ->
    read_guard:cancel(hd(Jobs)), S;
fill(#{jobs := Jobs, pending := Deadline} = S) ->
    {_, Ref} = Job = read_guard:start(task(S), Deadline),
    S#{current := Ref, jobs := Jobs ++ [Job], pending := none}.

permitted(#{access := {_, allowed} = Access}) -> Access =:= reads_data:access();
permitted(_) -> false.

settle(Result, S) ->
    case {permitted(S), Result} of
        {false, _} -> stop(denied, S);
        {true, {ok, Value}} -> S#{status := ready, value := Value};
        {true, Status} -> S#{status := Status}
    end.

render(#{kind := Id, query := Q, mode := Mode} = S) ->
    {Status, Text} = case permitted(S) of
        true -> {maps:get(status, S), maps:get(value, S)};
        false -> {denied, <<>>}
    end,
    {Title, Attr, Submit} = case Id of
        ~"search" -> {~"Find a ticket", #{'data-zev-change' => ~"run", 'data-zev-submit' => ~"run"}, []};
        ~"report" -> {~"Latency report", #{'data-zev-submit' => ~"run"},
            ?Button(#{id => ~"report-run", type => ~"submit"}, ~"Run")}
    end,
    Input = <<Id/binary, "-q">>,
    zev_html:render(?Section(#{id => Id, 'data-status' => atom_to_binary(Status), 'data-query' => Q}, [
        ?H2(?Label(#{for => Input}, Title)),
        ?Form(Attr#{id => <<Id/binary, "-form">>}, [
            ?Input(#{id => Input, name => ~"q", value => Q, maxlength => ~"80"}), Submit]),
        case Mode of
            sync -> [];
            _ -> ?Form(#{'data-zev-submit' => ~"cancel", id => <<Id/binary, "-stop">>},
                ?Button(#{id => <<Id/binary, "-cancel">>, type => ~"submit"}, ~"Cancel"))
        end,
        ?P(#{role => ~"status"}, [atom_to_binary(Status), ~" ",
            ?Span(#{id => <<Id/binary, "-result">>}, Text)])
    ])).
