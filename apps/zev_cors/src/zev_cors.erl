-module(zev_cors).
-moduledoc """
Exact origin allowlists for browser response access, never wildcards.

CORS supplies no authentication, authorization or CSRF protection. Ordinary
requests reach handlers even for disallowed origins; browser rejection does not
prove a write failed. Wrap the pipeline with `middleware/1`; decorate pre-context
listener errors with `early_error_headers/1`. Both validate options on construction.
""".
-compile(warn_missing_doc).
-export([middleware/1, early_error_headers/1]).

-doc """
Requires nonempty `origins`: exact pathless HTTP(S) origins. An entry that
writes its scheme's default port (`https://spa.test:443`) allows the same
origin without it, which is what browsers send. Defaults:
`methods => [<<"GET">>, <<"HEAD">>, <<"POST">>]`,
`headers => [<<"content-type">>, <<"x-csrf-token">>]`, `credentials => false`.
Methods are uppercase binary tokens; header names lowercase binary tokens,
excluding `*`. Use `expose_headers` for a list of lowercase response header
names visible to allowed origins on ordinary responses. Set `max_age` to
a nonnegative number of seconds for successful preflights. Browsers can
cap the lifetime. Both headers are omitted by default.
Unknown/invalid settings raise `{invalid_option, cors, Key, Reason}`.

OPTIONS with `access-control-request-method` is preflight: allowed origin/method/
headers return 204 with allow headers; rejection returns JSON 403. Requested
header comparison is case-insensitive. Ordinary requests call the handler with
`zev_diagnostics` error recovery. Responses vary by Origin; preflights also vary
by requested method/headers. Echo allowed origins; `credentials => true` adds
`access-control-allow-credentials: true`.
""".
-spec middleware(map()) -> zev_http:middleware().
middleware(Options) ->
    #{origins := Origins, methods := Methods, headers := Headers,
      credentials := Credentials, expose := Expose, cache := Cache} = policy(Options),
    fun(#{request := #{method := Method, headers := RequestHeaders}} = Ctx, Next) ->
        Origin = maps:get(<<"origin">>, RequestHeaders, undefined),
        Allowed = lists:member(Origin, Origins),
        Preflight = Method =:= <<"OPTIONS">> andalso maps:is_key(<<"access-control-request-method">>, RequestHeaders),
        Response = case {Preflight, Allowed} of
            {true, true} -> preflight(RequestHeaders, Methods, Headers, Cache);
            {true, false} -> denied();
            {false, _} -> zev_diagnostics:recover(maps:get(request, Ctx), fun() -> Next(Ctx) end)
        end,
        Varied = vary(Response, case Preflight of
            true -> [<<"Origin">>, <<"Access-Control-Request-Method">>, <<"Access-Control-Request-Headers">>];
            false -> [<<"Origin">>]
        end),
        Extra = case Allowed andalso not Preflight of true -> Expose; false -> #{} end,
        maps:fold(fun zev_http:header/3, Varied,
            maps:merge(Extra, origin_headers(Origin, Origins, Credentials)))
    end.

%% Transport errors have no application context. Only the validated Origin
%% allowlist and credentials setting are needed to decorate their responses.
-doc """
Validates the full `middleware/1` policy; returns a function taking lowercase
binary request headers and returning `vary: Origin`, plus allow-origin and
optional allow-credentials for exact allowed origins. Decorates transport errors
before middleware; no preflight validation or response construction.
""".
-spec early_error_headers(map()) -> fun((map()) -> #{binary() => binary()}).
early_error_headers(Options) ->
    #{origins := Origins, credentials := Credentials} = policy(Options),
    fun(RequestHeaders) ->
        Origin = maps:get(<<"origin">>, RequestHeaders, undefined),
        (origin_headers(Origin, Origins, Credentials))#{<<"vary">> => <<"Origin">>}
    end.

policy(Options) ->
    zev_options:allowed(Options, [origins, methods, headers, credentials, expose_headers, max_age], cors),
    Origins = zev_options:required(Options, origins, cors),
    require(is_list(Origins) andalso Origins =/= [] andalso lists:all(fun zev_origin:valid/1, Origins),
        origins, expected_nonempty_origin_list),
    Methods = maps:get(methods, Options, [<<"GET">>, <<"HEAD">>, <<"POST">>]),
    Headers = maps:get(headers, Options, [<<"content-type">>, <<"x-csrf-token">>]),
    Credentials = maps:get(credentials, Options, false),
    require(is_boolean(Credentials), credentials, expected_boolean),
    require(is_list(Methods) andalso Methods =/= [] andalso lists:all(fun method/1, Methods),
        methods, expected_nonempty_method_list),
    require(is_list(Headers) andalso lists:all(fun header_name/1, Headers), headers, expected_header_list),
    Expose = maps:get(expose_headers, Options, []),
    require(is_list(Expose) andalso lists:all(fun header_name/1, Expose),
        expose_headers, expected_header_list),
    Extra = case Expose of
        [] -> #{};
        _ -> #{~"access-control-expose-headers" => join(Expose)}
    end,
    Cache = case maps:find(max_age, Options) of
        error -> #{};
        {ok, Seconds} ->
            require(is_integer(Seconds) andalso Seconds >= 0, max_age, expected_nonnegative_integer),
            #{~"access-control-max-age" => integer_to_binary(Seconds)}
    end,
    #{origins => lists:map(fun zev_origin:canonical/1, Origins), methods => Methods,
      headers => Headers, credentials => Credentials, expose => Extra, cache => Cache}.

origin_headers(Origin, Origins, Credentials) ->
    case lists:member(Origin, Origins) of
        true ->
            Headers = #{<<"access-control-allow-origin">> => Origin},
            case Credentials of
                true -> Headers#{<<"access-control-allow-credentials">> => <<"true">>};
                false -> Headers
            end;
        false -> #{}
    end.

require(Test, Key, Reason) -> zev_options:require(Test, cors, Key, Reason).

preflight(Request, Methods, Headers, Cache) ->
    Method = maps:get(<<"access-control-request-method">>, Request),
    Requested = requested_headers(maps:get(<<"access-control-request-headers">>, Request, <<>>)),
    case lists:member(Method, Methods) andalso Requested =/= invalid andalso
        lists:all(fun(H) -> lists:member(H, Headers) end, Requested) of
        true -> zev_http:response(204, Cache#{
            <<"access-control-allow-methods">> => join(Methods),
            <<"access-control-allow-headers">> => join(Headers)}, <<>>);
        false -> denied()
    end.
requested_headers(<<>>) -> [];
requested_headers(Value) ->
    Names = [requested_name(N) || N <- binary:split(Value, <<",">>, [global])],
    case lists:all(fun header_name/1, Names) of true -> Names; false -> invalid end.
%% Header bytes need not be valid UTF-8, which `string` requires of a binary.
%% Names are ASCII tokens: fold case per byte; `header_name/1` refuses the rest.
requested_name(Value) ->
    << <<(ascii_lowercase(C))>> || C <- string:trim(binary_to_list(Value), both, " \t") >>.
ascii_lowercase(C) when C >= $A, C =< $Z -> C + 32;
ascii_lowercase(C) -> C.
method(Value) when is_binary(Value) -> re:run(Value, ~B/^[A-Z]+\z/, [{capture, none}]) =:= match;
method(_) -> false.
header_name(Value) when is_binary(Value) ->
    Value =/= <<"*">> andalso re:run(Value, ~B/^[!#$%&'*+.^_`|~0-9a-z-]+\z/, [{capture, none}]) =:= match;
header_name(_) -> false.
denied() -> zev_http:json(403, #{error => cors_rejected}).
join(Values) -> iolist_to_binary(lists:join(<<", ">>, Values)).
vary(#{headers := Headers} = Response, Names) ->
    Existing = maps:get(<<"vary">>, Headers, <<>>),
    Value = case Existing of <<>> -> join(Names); <<"*">> -> <<"*">>; _ -> join([Existing | Names]) end,
    zev_http:header(<<"vary">>, Value, Response).
