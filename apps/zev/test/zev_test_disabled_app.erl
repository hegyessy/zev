-module(zev_test_disabled_app).
-behaviour(zev_app).
-export([routes/0, config/0]).
routes() -> [].
config() -> #{views => false, static => false}.
