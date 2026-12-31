-module(zev_docs).
-behaviour(zev_app).
-export([routes/0, config/0]).

routes() ->
    Docs = zev_docs_catalog:middleware(),
    [
        {get, <<"/">>, [Docs], zev_view:page(zev_docs_page)},
        {get, <<"/docs/:slug">>, [Docs], zev_view:page(zev_docs_page)},
        {get, <<"/health">>, fun zev_docs_api:health/1}
    ].

config() ->
    #{
        views => #{
            engines => #{markdown => {zev_docs_markdown, #{trusted_html => true}}}
        },
        middleware => [fun zev_docs_middleware:context/2]
    }.
