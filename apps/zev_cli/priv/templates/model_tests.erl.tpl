-module(@@MODEL@@_tests).
-include_lib("eunit/include/eunit.hrl").

validation_test() ->
    Fields = #{@@EXAMPLE@@},
    #{errors := Errors} = zev_model:change(@@MODEL@@, Fields),
    ?assertEqual(#{}, Errors),
    ?assertMatch(#{errors := #{@@FIRST@@ := invalid_type}},
        zev_model:change(@@MODEL@@, Fields#{@@FIRST@@ := {invalid, value}})),
    ?assertMatch(#{errors := #{~"unexpected" := unknown}},
        zev_model:change(@@MODEL@@, Fields#{~"unexpected" => true})).
