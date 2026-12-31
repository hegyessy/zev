-module(owned_resource_template_tests).
-include_lib("eunit/include/eunit.hrl").

ownership_pages_keep_generated_templates_test_() ->
    {timeout, 30, fun() -> tasknotes_test_db:with_store(fun(Store) ->
        Templates = zev_mustache:discover(filename:join(code:priv_dir(tasknotes), "views")),
        page_journey(tasknotes_todo_page, Store, Templates)
    end) end}.

page_journey(Page, Store, Templates) ->
    {ok, Sessions} = zev_session_memory:start_link(#{}),
    try
        Session = zev_session:middleware(#{store => {zev_session_memory, Sessions},
            namespace => ~"owned_templates", origin => ~"https://app.test"}),
        Assign = fun(#{state := State} = Ctx, Next) ->
            Next(Ctx#{store => Store, state => State#{user_id => ~"alice"}})
        end,
        Views = zev_view:middleware(#{engine => mustache,
            engines => #{mustache => {zev_mustache, Templates}}}),
        Routes = [{get, ~"/todos", zev_view:page(Page, index)},
            {get, ~"/todos/new", zev_view:page(Page, new)},
            {get, ~"/todos/:id", zev_view:page(Page, show)},
            {get, ~"/todos/:id/edit", zev_view:page(Page, edit)},
            {post, ~"/todos/:id/delete", zev_view:page(Page, delete)}],
        App = zev_web:compile(Routes, [Session, zev_csrf:middleware(), Assign, Views]),
        Client = zev_test:new(App, ~"https://app.test"),
        {New, Client1} = zev_test:get(Client, ~"/todos/new"),
        ?assertMatch(#{status := 200}, New),
        ?assertMatch(#{method := post, action := ~"/todos"}, zev_test:form(New, ~"/todos")),
        contains(New, ~"href=\"/todos\""),
        {Index, _} = zev_test:get(Client1, ~"/todos"),
        contains(Index, ~"href=\"/todos/new\""),
        ?assertMatch(#{method := get, action := ~"/todos"}, zev_test:form(Index, ~"/todos")),
        {ok, #{id := Id}} = zev_store:create(Store, tasknotes_todo,
            #{title => ~"Owned template record", completed => false, owner_id => ~"alice"}),
        Path = tasknotes_todo_paths:show(Id),
        {Show, Client2} = zev_test:get(Client1, Path),
        ?assertMatch(#{status := 200}, Show),
        contains(Show, <<"href=\"", Path/binary, "/edit\"">>),
        contains(Show, ~"href=\"/todos\""),
        Delete = <<Path/binary, "/delete">>,
        ?assertMatch(#{method := post, action := Delete}, zev_test:form(Show, Delete)),
        {Edit, Client3} = zev_test:get(Client2, <<Path/binary, "/edit">>),
        ?assertMatch(#{status := 200}, Edit),
        ?assertMatch(#{method := post, action := Path}, zev_test:form(Edit, Path)),
        contains(Edit, ~"href=\"/todos\""),
        contains(Edit, <<"href=\"", Path/binary, "\"">>),
        {Deleted, _} = zev_test:submit(Client3, zev_test:form(Show, Delete), #{}),
        ?assertMatch(#{status := 303, headers := #{~"location" := ~"/todos"}}, Deleted),
        ?assertEqual(not_found, zev_store:get(Store, tasknotes_todo, Id))
    after gen_server:stop(Sessions) end.

contains(Response, Text) ->
    ?assertNotEqual(nomatch, binary:match(zev_test:body(Response), Text)).
