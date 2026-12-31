-module(zev_test_live_tests).
-include_lib("eunit/include/eunit.hrl").
-export([config/0, routes/0, mount/1, handle_event/3, render/1]).

-define(PATH, ~"/categories/42?tab=history").

config() ->
    #{views => false, static => false, startup_log => false,
      sessions => #{origin => ~"https://ledger.test", namespace => ~"journey"}}.

routes() ->
    SignIn = fun(Ctx) ->
        zev_http:html([~"<form method='post' action='/login'><input type='hidden' name='csrf' value='",
            zev_session:token(Ctx), ~"'></form>"])
    end,
    Login = fun(_) -> zev_session:renew(#{user => ada}, zev_http:redirect(?PATH)) end,
    Allowed = fun(#{state := #{ledger := Tab}} = Ctx) ->
        zev_session:get(user, Ctx) =:= ada andalso not ets:member(Tab, revoked)
    end,
    Show = fun(Ctx) -> zev_http:html(zev_live:component(Ctx)) end,
    Private = zev_live:components(#{~"category" => #{module => ?MODULE, authorize => Allowed}},
        [{get, ~"/categories/:id", Show}]),
    zev_web:group([zev:browser()], [{get, ~"/login", SignIn}, {post, ~"/login", Login} | Private]).

mount(#{params := #{~"id" := ~"42"}, request := #{query_string := ~"tab=history"},
        state := #{ledger := Tab}, live := #{connected := Connected}} = Ctx) ->
    ada = zev_session:get(user, Ctx),
    Mode = case Connected of true -> ~"Connected"; false -> ~"Initial" end,
    {ok, {Tab, Mode, ~"Ready"}}.

render({Tab, Mode, Note}) ->
    [{_, Balance, _}] = ets:lookup(Tab, account),
    [Mode, ~" · Café 🍵 ", integer_to_binary(Balance), ~" <output>", Note, ~"</output>",
     ~"<form id='transfer' data-zev-change='preview' data-zev-submit='save'>",
     ~"<input type='hidden' name='category' value='42'><input name='amount'></form>",
     ~"<form id='remove' data-zev-submit='delete'><input name='confirm'><button>Delete</button></form>"].

handle_event(~"preview", #{~"category" := ~"42", ~"amount" := ~"15"}, {Tab, Mode, _}) ->
    {ok, {Tab, Mode, ~"Preview 15"}};
handle_event(~"save", #{~"category" := ~"42", ~"amount" := ~"15"}, {Tab, Mode, _}) ->
    [{account, Balance, History}] = ets:lookup(Tab, account),
    ets:insert(Tab, {account, Balance + 15, [15 | History]}),
    {ok, {Tab, Mode, ~"Saved"}};
handle_event(~"delete", #{~"confirm" := ~"yes"}, _) -> {replace, ~"/categories"};
handle_event(~"delete", _, {Tab, Mode, _}) -> {ok, {Tab, Mode, ~"Confirm deletion"}}.

private_journey_test() ->
    {ok, _} = application:ensure_all_started(zev_live),
    Tab = ets:new(ledger, [public]),
    ets:insert(Tab, {account, 20, []}),
    Assign = fun(Ctx, Next) -> Next(zev_http:assign(ledger, Tab, Ctx)) end,
    try zev_test:with_app(?MODULE, #{middleware => [Assign]}, fun(Guest) ->
        {Form, Start} = zev_test:get(Guest, ~"/login"),
        {#{status := 303}, Client} = zev_test:submit(Start, zev_test:form(Form, ~"/login"), #{}),
        Fields = #{~"amount" => ~"15"},
        Old = zev_test_live:with_component(Client, ?PATH, ~"category", fun(Page, Mounted) ->
            contains(zev_test:body(Page), ~"Initial · Café 🍵 20"),
            contains(zev_test_live:html(Mounted), ~"Connected · Café 🍵 20"),
            ?assertError({invalid_test_form, form_not_found},
                zev_test_live:submit(Mounted, ~"missing", #{})),
            ?assertError({invalid_test_form, missing_live_event},
                zev_test_live:change(Mounted, ~"remove", #{})),
            {Pid, Ref} = spawn_monitor(fun() ->
                ?assertError(live_component_out_of_scope,
                    zev_test_live:submit(Mounted, ~"transfer", Fields))
            end),
            receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason)
            after 1000 -> error(scope_check_timeout) end,
            {ok, Preview} = zev_test_live:change(Mounted, ~"transfer", Fields),
            contains(zev_test_live:html(Preview), ~"Preview 15"),
            ?assertEqual([{account, 20, []}], ets:lookup(Tab, account)),
            {ok, Same} = zev_test_live:change(Preview, ~"transfer", Fields),
            ?assertEqual(zev_test_live:html(Preview), zev_test_live:html(Same)),
            {ok, Saved} = zev_test_live:submit(Same, ~"transfer", Fields),
            contains(zev_test_live:html(Saved), ~"35 <output>Saved"),
            ?assertEqual([{account, 35, [15]}], ets:lookup(Tab, account)),
            {ok, Rejected} = zev_test_live:submit(Saved, ~"remove", #{}),
            contains(zev_test_live:html(Rejected), ~"Confirm deletion"),
            Rejected
        end),
        ?assertError(live_component_out_of_scope, zev_test_live:submit(Old, ~"transfer", Fields)),
        zev_test_live:with_component(Client, ?PATH, ~"category", fun(_, Mounted) ->
            contains(zev_test_live:html(Mounted), ~"35 <output>Ready"),
            ets:insert(Tab, {revoked, true}),
            ?assertEqual({error, 403}, zev_test_live:submit(Mounted, ~"transfer", Fields)),
            ?assertEqual([{account, 35, [15]}], ets:lookup(Tab, account))
        end),
        ets:delete(Tab, revoked),
        zev_test_live:with_component(Client, ?PATH, ~"category", fun(_, Mounted) ->
            ?assertEqual({replace, ~"/categories"},
                zev_test_live:submit(Mounted, ~"remove", #{~"confirm" => ~"yes"}))
        end)
    end)
    after ets:delete(Tab) end.

contains(Html, Text) -> ?assertNotEqual(nomatch, binary:match(Html, Text)).
