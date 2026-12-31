%% All readers in this loopback fixture share one synthetic account.
%% Only the process reading lab commands from stdin can change the data.
-module(inbox).
-moduledoc false.
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([start/0, routes/0, command/1, mount/1, handle_info/2, render/1]).

start() ->
    ets:new(?MODULE, [named_table, protected, {read_concurrency, true}]),
    install(#{version => 1, role => agent, next => 121, tickets => tickets(1)}).

tickets(First) -> [{N, 1} || N <- lists:seq(First, First + 119)].

routes() ->
    Main = #{module => ?MODULE, authorize => fun allowed/1},
    zev_live:components(#{~"main" => Main},
        [{get, ~"/inbox", [zev:browser()], fun page/1}]).

allowed(_) -> ets:lookup_element(?MODULE, role, 2) =/= revoked.

page(Ctx) ->
    case zev_live:component(Ctx) of
        [] -> zev_http:text(403, ~"Access ended.");
        Preview -> commons:page(Ctx, board, ~"Support inbox", zev_html:raw(Preview))
    end.

mount(#{live := #{connected := Connected}}) ->
    Signal = case Connected of
        true ->
            {ok, Ref, _} = zev_events:subscribe([inbox]),
            Ref;
        false -> undefined
    end,
    {ok, #{signal => Signal, version => version()}}.

handle_info(zev_events_changed, #{signal := Signal} = State) ->
    ok = zev_events:acknowledge(Signal),
    {ok, State#{version := version()}};
handle_info(_, State) -> {ok, State}.

version() -> ets:lookup_element(?MODULE, version, 2).
read() -> ets:lookup_element(?MODULE, view, 2).

%% Replace the entire visible projection together with the access decision.
install(#{version := V, role := Role, tickets := Tickets} = State) ->
    View = case Role of
        revoked -> #{version => V, error => forbidden};
        _ -> #{version => V, role => Role,
            rows => [project(Role, N, Rev) || {N, Rev} <- Tickets, Role =:= agent orelse N rem 2 =:= 1]}
    end,
    true = ets:insert(?MODULE, [{state, State}, {role, Role}, {version, V}, {view, View}]),
    ok.

project(agent, N, Rev) ->
    (project(customer, N, Rev))#{note => <<"Internal ", (num(N))/binary>>};
project(customer, N, Rev) ->
    #{id => N, rev => Rev}.

command("read") -> read();
command(Command) ->
    #{version := V} = State = ets:lookup_element(?MODULE, state, 2),
    case change(string:lexemes(Command, " "), State) of
        {Reply, Next} ->
            ok = install(Next#{version := V + 1}),
            ok = zev_events:publish(inbox),
            Reply#{version => V + 1};
        Reason -> #{error => Reason, version => V}
    end.

change(_, #{role := revoked}) -> forbidden;
change(["revoke"], S) -> {#{}, S#{role := revoked}};
change(["downgrade"], #{role := agent} = S) -> {#{}, S#{role := customer}};
change(["reset"], #{next := N} = S) ->
    {#{}, S#{tickets := tickets(N), next := N + 120}};
change(["add"], #{next := N, tickets := Rows, role := agent} = S) when length(Rows) < 160 ->
    {#{id => N}, S#{tickets := [{N, 1} | Rows], next := N + 1}};
change([Op, Key], #{tickets := Rows, role := Role} = S) ->
    case string:to_integer(Key) of
        {N, []} when Role =:= agent orelse N rem 2 =:= 1 ->
            case lists:keytake(N, 1, Rows) of
                false -> missing;
                {value, {N, R} = Row, Rest} ->
                    case Op of
                        "delete" -> {#{}, S#{tickets := Rest}};
                        "move" -> {#{}, S#{tickets := [Row | Rest]}};
                        "update" -> {#{}, S#{tickets := lists:keyreplace(N, 1, Rows, {N, R + 1})}};
                        _ -> invalid
                    end
            end;
        _ -> invalid
    end;
change(_, _) -> invalid.

%% A downgrade can land between receiving a wakeup and rendering. The
%% wakeup carries a change number only. Read the current projection here.
render(_) -> display(read()).

display(#{error := forbidden}) -> ~"";
display(#{version := V, role := Role, rows := Rows}) ->
    Items = [{N, Row} || #{id := N} = Row <- Rows],
    List = zev_html:raw(zev_live:rows({inbox, Role}, Items, fun(Row) -> zev_html:render(ticket(Row)) end)),
    zev_html:render(?Div(#{id => ~"inbox", 'data-version' => num(V),
        'data-role' => atom_to_binary(Role), style => ~"height:250px;overflow:auto"}, List)).

ticket(#{id := N, rev := Rev} = Row) ->
    Id = num(N),
    Text = [~"Ticket ", Id, ~" · revision ", num(Rev)],
    Body = case Row of
        #{note := Note} ->
            Draft = <<"draft-", Id/binary>>,
            [?Form(#{id => <<"form-", Id/binary>>, method => ~"post"}, [
                ?Label(#{for => Draft}, Text),
                ?Input(#{id => Draft, name => ~"draft", type => ~"text"})
            ]), ?Span(Note)];
        _ -> ?Strong(Text)
    end,
    ?Article(#{id => row_id(N), 'data-rev' => num(Rev)}, Body).

row_id(N) -> <<"row-", (num(N))/binary>>.
num(N) -> integer_to_binary(N).
