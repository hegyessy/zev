-module(zev_test_config_app).
-behaviour(zev_app).
-export([routes/0, config/0]).
routes() -> [{get, <<"/">>, fun(_) -> zev_http:text(<<"configured">>) end}].
config() ->
    #{port => 4040, views => #{engines => #{custom => {test_renderer, #{old => true, shared => old}},
        untouched => {test_renderer, #{keep => true}}}},
      static => #{prefix => <<"/assets">>}}.
