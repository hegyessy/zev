-module(generator_model_contract_tests).
-include_lib("eunit/include/eunit.hrl").

model_test() ->
    Model = generator_app_member,
    zev_store:temporary([Model], fun(Store) ->
        Fields = #{name => ~"Ada", age => 36, active => true,
            note => null, rank => null, verified => null},
        ?assertMatch({error, {validation, #{unknown := unknown}}},
            zev_store:create(Store, Model, Fields#{unknown => true})),
        ?assertMatch({error, {validation, #{age := invalid_type}}},
            zev_store:create(Store, Model, Fields#{age => ~"36"})),
        {ok, #{id := Id} = Row} = zev_store:create(Store, Model, Fields),
        ?assert(is_integer(Id)),
        ?assertEqual(Fields, maps:with(maps:keys(Fields), Row)),
        {ok, Row} = zev_store:get(Store, Model, Id),
        {ok, #{name := ~"Grace", age := 36} = Edited} = zev_store:update(Store, Row, #{name => ~"Grace"}),
        ?assertEqual({error, conflict}, zev_store:update(Store, Row, #{name => ~"Stale"})),
        ?assertEqual({error, conflict}, zev_store:delete(Store, Row)),
        ok = zev_store:delete(Store, Edited),
        ?assertEqual(not_found, zev_store:get(Store, Model, Id))
    end).
