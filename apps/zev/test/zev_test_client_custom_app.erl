-module(zev_test_client_custom_app).
-behaviour(zev_app).
-export([config/0, routes/0]).

config() -> (zev_test_client_app:config())#{sessions => #{
    origin => ~"https://app.test", namespace => ~"client_test",
    store => {zev_session_memory, development_sessions}}}.
routes() -> zev_test_client_app:routes().
