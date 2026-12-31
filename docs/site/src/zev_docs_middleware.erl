-module(zev_docs_middleware).
-export([context/2]).

context(Ctx, Next) ->
    %% Keep documentation responses private to this browser and limit capabilities.
    Response = Next(Ctx),
    WithCache = zev_http:header(<<"cache-control">>, <<"no-store">>, Response),
    zev_http:header(<<"content-security-policy">>,
        <<"default-src 'none'; style-src 'self'; script-src 'self'; "
          "form-action 'self'; base-uri 'none'; frame-ancestors 'none'">>,
        WithCache).
