-module(generator_paths_contract_tests).
-include_lib("eunit/include/eunit.hrl").

paths_test() ->
    {ok, {docs_v1, _, _, _, _, _, Docs}} = code:get_doc(generator_app_member_paths),
    [?assert(lists:any(fun({{function, F, A}, _, _, Doc, _}) ->
        F =:= Function andalso A =:= Arity andalso is_map(Doc);
        (_) -> false
    end, Docs)) || {Function, Arity} <- [{collection, 0}, {pattern, 1},
        {index, 0}, {new, 0}, {show, 1}, {edit, 1}, {delete, 1}]],
    ?assertEqual(~"/people", generator_app_member_paths:index()),
    ?assertEqual(~"/people/new", generator_app_member_paths:new()),
    ?assertEqual(~"/books", generator_app_book_paths:index()),
    ?assertEqual(~"/parcels", generator_app_parcel_paths:index()),
    [?assertEqual(<<"/people", Suffix/binary>>, generator_app_member_paths:pattern(Action)) ||
        {Action, Suffix} <- [{index, <<>>}, {new, ~"/new"}, {show, ~"/:id"},
            {edit, ~"/:id/edit"}, {delete, ~"/:id/delete"}]],
    ?assertEqual(~"/people/42", generator_app_member_paths:show(42)),
    ?assertEqual(~"/people/42/edit", generator_app_member_paths:edit(42)),
    ?assertEqual(~"/people/42/delete", generator_app_member_paths:delete(42)),
    %% A helper exists even when generation omitted the delete endpoint.
    ?assertEqual(~"/books/42/delete", generator_app_book_paths:delete(42)).

%% Exercise application middleware and the actual named pool with a private
%% SQLite file. A second connection checks what the requests committed.
with_store(Fun) ->
    Models = generator_app_db:models(),
    Path = filename:absname("test-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12))) ++ ".sqlite3"),
    {ok, Store} = zev_store:open(Path, Models),
    try
        ok = zev_store:migrate(Store),
        {ok, Pool} = zev_pool:start_link(generator_app_db,
            fun() -> #{models => Models, database => Path} end),
        try
            ready(200),
            Fun(Store)
        after gen_server:stop(Pool) end
    after
        ok = zev_store:close(Store),
        ok = file:delete(Path)
    end.

ready(0) -> error(zev_pool:status(generator_app_db));
ready(N) ->
    case zev_pool:status(generator_app_db) of
        {ok, #{idle := 1}} -> ok;
        _ -> timer:sleep(10), ready(N - 1)
    end.

resource_creation_journeys_test_() ->
    {timeout, 30, fun() ->
        with_store(fun(Store) ->
            zev_test:with_app(generator_app, #{sessions => #{store => memory,
                origin => ~"https://app.test", namespace => ~"creation_contract"}}, fun(Client) ->
                create_resource(Store, Client, generator_app_member, generator_app_member_paths,
                    #{~"name" => ~"Ada", ~"age" => ~"36", ~"active" => ~"true",
                      ~"note" => <<>>, ~"rank" => <<>>, ~"verified" => <<>>},
                    #{~"name" => <<>>}, ~"name",
                    #{name => ~"Ada", age => 36, active => true,
                      note => <<>>, rank => null, verified => null}),
                create_resource(Store, Client, generator_app_parcel, generator_app_parcel_paths,
                    #{~"label" => ~"Fragile parcel", ~"weight" => ~"12"},
                    #{~"weight" => ~"-1"}, ~"weight",
                    #{label => ~"Fragile parcel", weight => 12})
            end)
        end),
        %% Each owner gets a new schema, including both independently generated resources.
        with_store(fun(Store) ->
            ?assertMatch({ok, []}, zev_store:all(Store, generator_app_member)),
            ?assertMatch({ok, []}, zev_store:all(Store, generator_app_parcel))
        end)
    end}.

create_resource(Store, Client, Model, Paths, Values, InvalidValues, InvalidField, Attributes) ->
    ?assertMatch({ok, []}, zev_store:all(Store, Model)),
    {Denied, _} = zev_test:request(Client, get, Paths:new(),
        #{headers => #{~"x-generator-denied" => ~"true"}}),
    ?assertMatch(#{status := 403}, Denied),
    contains(Denied, ~"Application access denied"),
    {New, Client1} = zev_test:get(Client, Paths:new()),
    ?assertMatch(#{status := 200}, New),
    ?assertNotEqual(#{}, zev_test:cookies(Client1)),
    Form = zev_test:form(New, Paths:index()),
    {Forbidden, Client2} = zev_test:submit(Client1, Form, Values#{~"csrf" => ~"wrong"}),
    ?assertMatch(#{status := 403}, Forbidden),
    {Invalid, Client3} = zev_test:submit(Client2, Form, maps:merge(Values, InvalidValues)),
    ?assertMatch(#{status := 422}, Invalid),
    _ = zev_test:form(Invalid, Paths:index()),
    contains(Invalid, <<"name=\"", InvalidField/binary, "\" value=\"",
        (maps:get(InvalidField, InvalidValues))/binary, "\"">>),
    ?assertMatch({ok, []}, zev_store:all(Store, Model)),
    {Created, Client4} = zev_test:submit(Client3, Form, Values),
    ?assertMatch(#{status := 303}, Created),
    Path = maps:get(~"location", maps:get(headers, Created)),
    Prefix = <<(Paths:index())/binary, "/">>,
    [<<>>, Encoded] = binary:split(Path, Prefix),
    Id = binary_to_integer(Encoded),
    ?assertEqual(Path, Paths:show(Id)),
    {ok, Row} = zev_store:get(Store, Model, Id),
    ?assertEqual(Attributes, maps:with(maps:keys(Attributes), Row)),
    {Saved, _} = zev_test:follow(Client4, Created, 1),
    ?assertMatch(#{status := 200}, Saved).

renamed_resource_journey_test_() ->
    {timeout, 30, fun() -> with_store(fun(Store) ->
        zev_test:with_app(generator_app, #{sessions => #{store => memory,
            origin => ~"https://app.test", namespace => ~"paths_contract"}}, fun(Client) ->
            {Old, _} = zev_test:get(Client, ~"/members"),
            ?assertMatch(#{status := 404}, Old),
            {OldNew, _} = zev_test:get(Client, ~"/members/new"),
            ?assertMatch(#{status := 404}, OldNew),
            {New, _} = zev_test:get(Client, generator_app_member_paths:new()),
            ?assertMatch(#{status := 200}, New),
            contains(New, ~"<h1>Create member</h1>"),
            _ = zev_test:form(New, ~"/people"),
            assert_back_link(New),
            edit_journey(Store, Client),
            page_journey(Store, Client)
        end)
    end) end}.

edit_journey(Store, Client) ->
    Attributes = #{name => ~"Special record", age => 36, active => true,
        note => <<>>, rank => null, verified => null},
    {ok, #{id := Id}} = zev_store:create(Store, generator_app_member, Attributes),
    Path = generator_app_member_paths:show(Id),
    {List, Client1} = zev_test:get(Client, ~"/people"),
    ?assertMatch(#{status := 200}, List),
    contains(List, <<"href=\"", Path/binary, "\"">>),
    contains(List, ~"href=\"/people/new\""),
    _ = zev_test:form(List, ~"/people"),
    {Show, Client2} = zev_test:get(Client1, Path),
    ?assertMatch(#{status := 200}, Show),
    contains(Show, ~"Special record"),
    contains(Show, <<"href=\"", Path/binary, "/edit\"">>),
    _ = zev_test:form(Show, <<Path/binary, "/delete">>),
    assert_back_link(Show),
    {Edit, Client3} = zev_test:get(Client2, <<Path/binary, "/edit">>),
    ?assertMatch(#{status := 200}, Edit),
    assert_back_link(Edit),
    Form = zev_test:form(Edit, Path),
    Values = #{~"name" => ~"Saved special record", ~"age" => ~"36", ~"active" => ~"true",
        ~"note" => <<>>, ~"rank" => <<>>, ~"verified" => <<>>},
    {Invalid, Client4} = zev_test:submit(Client3, Form, Values#{~"age" => ~"bad"}),
    ?assertMatch(#{status := 422}, Invalid),
    _ = zev_test:form(Invalid, Path),
    contains(Invalid, ~"value=\"bad\""),
    assert_back_link(Invalid),
    {Saved, Client5} = zev_test:submit(Client4, Form, Values),
    ?assertMatch(#{status := 303, headers := #{~"location" := Path}}, Saved),
    {Conflict, Client6} = zev_test:submit(Client5, Form, Values#{~"name" => ~"Unsaved draft"}),
    ?assertMatch(#{status := 409}, Conflict),
    _ = zev_test:form(Conflict, Path),
    contains(Conflict, ~"Unsaved draft"),
    {Current, Client7} = zev_test:get(Client6, Path),
    contains(Current, ~"Saved special record"),
    {Deleted, Client8} = zev_test:submit(Client7,
        zev_test:form(Current, <<Path/binary, "/delete">>), #{}),
    ?assertMatch(#{status := 303, headers := #{~"location" := ~"/people"}}, Deleted),
    ?assertEqual(not_found, zev_store:get(Store, generator_app_member, Id)),
    {Missing, _} = zev_test:get(Client8, Path),
    ?assertMatch(#{status := 404}, Missing).

page_journey(Store, Client) ->
    Model = generator_app_member,
    Changes = [zev_model:change(Model, #{name => <<"A & B ", (integer_to_binary(N))/binary>>,
        age => N, active => true}) || N <- lists:seq(1, 101)],
    {ok, Saved} = zev_store:save_all(Store, Changes),
    #{id := Id} = lists:nth(100, Saved),
    {First, C1} = zev_test:get(Client, ~"/people?q=A+%26+B"),
    #{status := 200} = First,
    contains(First, <<"after=", (integer_to_binary(Id))/binary>>),
    contains(First, ~"q=A+%26+B"),
    ?assertEqual(nomatch, binary:match(zev_test:body(First), ~"A &amp; B 101")),
    Query = <<"/people?after=", (integer_to_binary(Id))/binary, "&q=A+%26+B">>,
    {Last, C2} = zev_test:get(C1, Query),
    contains(Last, ~"A &amp; B 101"),
    ?assertEqual(nomatch, binary:match(zev_test:body(Last), ~">Next</a>")),
    {#{status := 400}, _} = zev_test:get(C2, ~"/people?after=oops").

assert_back_link(Response) -> contains(Response, ~"href=\"/people\"").
contains(Response, Text) ->
    ?assertNotEqual(nomatch, binary:match(zev_test:body(Response), Text)).
