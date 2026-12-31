-module(zev_error_page_store).
-behaviour(zev_session_store).
-export([request/2]).
request({Store, Observer}, Operation) ->
    Observer ! {error_page_store_operation, element(1, Operation)},
    zev_session_memory:request(Store, Operation).
