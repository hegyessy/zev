%% Only the "dashboard" command loads this wrapper. The page has no Live
%% components, subscription or session of its own.
-module(reads_dashboard).
-moduledoc false.
-behaviour(zev_app).
-behaviour(zev_live).
-export([run/0, config/0, children/0, routes/0, mount/1, render/1, handle_event/3, handle_info/2]).

run() ->
    Token = binary:encode_hex(crypto:strong_rand_bytes(24)),
    application:set_env(reads, dashboard_key, Token),
    {ok, _} = zev:start(?MODULE),
    Port = zev:port(?MODULE),
    io:format("Dashboard http://127.0.0.1:~B/dashboard#~s~nSupport desk http://127.0.0.1:~B/helper~n"
              "Type burst, status, attach, detach or stop and press Return.~n", [Port, Token, Port]),
    try commands() after zev:stop(?MODULE) end.

commands() ->
    case io:get_line("") of
        eof -> ok;
        {error, Reason} -> error(Reason);
        "stop\n" -> ok;
        "burst\n" -> print(gen_server:call(reads_probe, burst)), commands();
        "attach\n" -> observer(zev_metrics:attach()), commands();
        "detach\n" -> observer(zev_metrics:detach()), commands();
        "status\n" -> print(#{observing => zev_metrics:snapshot() =/= disabled}), commands();
        _ -> commands()
    end.

%% Only the terminal process can release its own observation.
observer(ok) -> print(#{ok => true});
observer({error, Reason}) -> print(#{error => Reason}).

print(M) -> io:format("~ts~n", [json:encode(M)]).

config() -> reads:config().
children() -> [#{id => reads_probe, start => {reads_probe, start_link, []}}].

routes() ->
    {ok, Page} = file:read_file("experiments/reads/dashboard/index.html"),
    {ok, Key} = application:get_env(reads, dashboard_key),
    [{get, ~"/dashboard", fun(_) ->
        private(zev_http:header(~"content-security-policy", ~"frame-ancestors 'none'", zev_http:html(Page)))
    end},
     {get, ~"/dashboard/sample", fun(#{request := #{headers := Headers}}) ->
        case maps:get(~"x-dashboard-key", Headers, undefined) of
            Key ->
                case gen_server:call(reads_probe, sample) of
                    occupied -> private(zev_http:text(409, ~"Another observer owns the counters."));
                    Sample -> private(zev_http:json(Sample))
                end;
            _ -> private(zev_http:text(403, ~"Open the local link printed in the terminal."))
        end
    end} | reads:routes(?MODULE)].

private(Response) -> zev_http:header(~"cache-control", ~"no-store", Response).

mount(#{live := #{region := Kind, connected := Connected}} = Ctx) ->
    Connected andalso gen_server:cast(reads_probe, {watch, self(), Kind}),
    reads:mount(Ctx).

handle_event(Name, Fields, S) -> reads:handle_event(Name, Fields, S).
handle_info(slow_render, S) ->
    {ok, S#{resume => erlang:monotonic_time(millisecond) + 1800}};
handle_info(Message, S) -> reads:handle_info(Message, S).

render(S) ->
    case S of
        #{resume := Deadline} -> timer:sleep(max(0, Deadline - erlang:monotonic_time(millisecond)));
        _ -> ok
    end,
    reads:render(S).
