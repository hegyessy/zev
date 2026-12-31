-module(zev_docs_api).
-export([health/1]).

health(_) -> zev_http:json(#{status => <<"ok">>}).
