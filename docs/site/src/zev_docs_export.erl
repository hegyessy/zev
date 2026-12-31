%% The catalog and rendering pipeline belong to the docs application.
-module(zev_docs_export).
-export([build/2]).

build(Directory, Prefix) ->
    zev:export(zev_docs, Directory, #{
        pages => [Path || #{path := Path} <- zev_docs_catalog:catalog()],
        prefix => Prefix,
        overrides => #{port => 0, request_log => false}
    }).
