-module(zev_test_client_broken_app).
-behaviour(zev_app).
-export([config/0, routes/0]).
config() -> zev_test_client_app:config().
routes() -> error(broken_routes).
