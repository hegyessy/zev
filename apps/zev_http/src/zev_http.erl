-module(zev_http).
-moduledoc """
HTTP values, parsers, and functional middleware.

Handlers receive a context and return a response map. Bodies are byte iodata:
binaries, byte lists, or nested lists of both. Encode Unicode as UTF-8. The
server adapter owns transmission and framing.

`text/1`, `html/1`, `json/1`, and `response/3` validate on construction.
`html/1` takes rendered HTML without escaping. Read captures with `param/2`,
query fields with `query/1`, URL-encoded forms with `form/1`, and JSON request
values with `json_body/1`; names remain binaries. Handlers/middleware own
application validation and authorization.
""".
-compile(warn_missing_doc).
-export([response/3, text/1, text/2, json/1, json/2, html/1, html/2,
         redirect/1, redirect/2, header/3, cookie/4, form/1, form/2, form_parser/1, json_body/1, json_body/2,
         query/1, query/2,
         param/2, assign/3, pipeline/2, validate/1]).
-export_type([request/0, context/0, response/0, handler/0, middleware/0, response_metadata/0, form_options/0]).

-doc """
Adapter-supplied request. Method/path/body/raw query are binaries; headers map
lowercase binary names to binary values. Parsers receive the complete body.
Listener limits may reject requests before dispatch.
""".
-type request() :: #{
    method := binary(), path := binary(), headers := #{binary() => binary()},
    body := binary(), query_string := binary(), websocket_connection => pid()
}.
-doc """
Request, decoded binary captures in `params`, and request-local `state` set by
`assign/3`. Middleware may add top-level fields. When using `zev_view`,
reserve `view` for renderer settings, `data` for page data, `content` and
`head` for layout slots and `'$zev_render_stack'` for the render cycle check.
Keep application-specific values in `state`.
""".
-type context() :: #{request := request(), params := #{binary() => binary()},
    state := map(), atom() => term()}.
-doc """
Status, header map (lowercase binary names, binary values), and byte-iodata body.
`cookie/4` stores cookies separately; session middleware consumes pending
session operations. Construct SSE metadata with `zev_sse:response/2`.
A WebSocket handoff from `zev_cowboy:websocket/3` carries status 101.
""".
-type response() :: #{status := 101 | 200..599, websocket => {module(), term()},
    '$websocket_required' => true, headers := #{binary() => binary()}, body := iodata(),
    cookies => #{binary() => {binary(), map()}}, zev_session => [term()], stream => map()}.
-doc """
Pending session operations from `zev_session` helpers. Session middleware applies
these opaque operations before transmission.
""".
-type response_metadata() :: #{zev_session => [term()]}.
-doc "A function receiving a request context and returning an HTTP response.".
-type handler() :: fun((context()) -> response()).
-doc """
Receives a context and next handler. May call `Next(Ctx)` with an updated
context, modify its response, or return a response without calling `Next`.
""".
-type middleware() :: fun((context(), handler()) -> response()).

-doc """
Constructs and validates a response; see `validate/1` for restrictions.
Headers use lowercase binary names and binary values. Preserves body iodata;
does not infer a content type.
""".
-spec response(200..599, map(), iodata()) -> response().
response(Status, Headers, Body) ->
    validate(#{status => Status, headers => Headers, body => Body}).

-doc "Returns a 200 plain-text response. Equivalent to `text(200, Body)`.".
-spec text(iodata()) -> response().
text(Body) -> text(200, Body).
-doc """
Returns `text/plain; charset=utf-8` with the given status. Preserves UTF-8 byte
iodata; does not transcode character lists.
""".
-spec text(200..599, iodata()) -> response().
text(Status, Body) ->
    response(Status, #{<<"content-type">> => <<"text/plain; charset=utf-8">>}, Body).

-doc "Returns a 200 JSON response. Equivalent to `json(200, Value)`.".
-spec json(term()) -> response().
json(Value) -> json(200, Value).
-doc """
Encodes with OTP `json:encode/1` and returns `application/json` with the given
status. Unsupported values raise encoding errors.
""".
-spec json(200..599, term()) -> response().
json(Status, Value) ->
    response(Status, #{<<"content-type">> => <<"application/json">>}, json:encode(Value)).

-doc "Returns a 200 HTML response. Equivalent to `html(200, Body)`.".
-spec html(iodata()) -> response().
html(Body) -> html(200, Body).
-doc """
Returns `text/html; charset=utf-8` with the given status and unchanged byte
iodata. Pass rendered UTF-8 HTML, such as `zev_html:render/1` output; no escaping
or sanitization occurs here.
""".
-spec html(200..599, iodata()) -> response().
html(Status, Body) ->
    response(Status, #{<<"content-type">> => <<"text/html; charset=utf-8">>}, Body).

-doc """
Equivalent to `redirect(303, Location)`: an empty redirect followed with GET,
suitable after a successful form submission.
""".
-spec redirect(binary()) -> response().
redirect(Location) -> redirect(303, Location).
-doc """
Returns an empty redirect with a `location` header. Checks Location as a header
value; the application must validate the destination URL. Supported statuses
are 301, 302, 303, 307, and 308.
""".
-spec redirect(301 | 302 | 303 | 307 | 308, binary()) -> response().
redirect(Status, Location) when Status =:= 301; Status =:= 302; Status =:= 303;
    Status =:= 307; Status =:= 308 ->
    response(Status, #{<<"location">> => Location}, <<>>).

-doc """
Parses an `application/x-www-form-urlencoded` request body.

Returns `{ok, Fields}` with binary keys and values, or `{error, Status}`:

- `400`: malformed encoding, duplicate keys, a field without `=`, or more than
  128 fields.
- `413`: body larger than 65,536 bytes.
- `415`: missing or unsupported content type, including one with bytes that
  are not valid UTF-8. The media type is case-insensitive and may have
  surrounding spaces/tabs; parameters such as `charset` are accepted after it.

Empty body returns `{ok, #{}}`. An empty pair, as in `name=Ada&`, is skipped.
Live components use separate payload and upload decoding.
""".
-spec form(context()) -> {ok, #{binary() => binary()}} | {error, 400 | 413 | 415}.
form(Ctx) -> form(Ctx, #{}).

-doc "URL-encoded body limits and decoded names that can repeat.".
-type form_options() :: #{max_bytes => non_neg_integer(), max_fields => non_neg_integer(),
    list_fields => [binary()]}.
-doc "Decoded fields or an HTTP error status.".
-type form_result() :: {ok, #{binary() => binary() | [binary()]}} | {error, 400 | 413 | 415}.

-doc """
Parses a URL-encoded form as in `form/1` with nonnegative `max_bytes` (65536)
and `max_fields` (128). Empty pairs count toward the field limit. The byte
limit applies before checking the content type. Listener limits still apply.
Names in `list_fields` (default `[]`) yield lists in submission order, even
for a single value. Other names must be unique. Absent names stay absent.
On routes using `zev_csrf`, configure its `form` option before dispatch.
Invalid options raise `{invalid_option, form, Key, Reason}`.
""".
-spec form(context(), form_options()) -> form_result().
form(Ctx, Options) ->
    Parse = form_parser(Options),
    Parse(Ctx).

-doc "Validates form/2 options once and returns a reusable parser for middleware.".
-spec form_parser(form_options()) -> fun((context()) -> form_result()).
form_parser(Options) ->
    zev_options:allowed(Options, [max_bytes, max_fields, list_fields], form),
    Names = maps:get(list_fields, Options, []),
    zev_options:require(is_list(Names) andalso lists:all(fun is_binary/1, Names),
        form, list_fields, expected_binary_list),
    Lists = maps:from_keys(Names, true),
    Bytes = zev_options:limit(Options, max_bytes, 65536, form),
    Fields = zev_options:limit(Options, max_fields, 128, form),
    fun(Ctx) -> parse_form(Ctx, Bytes, Fields, Lists) end.

parse_form(Ctx, Bytes, Fields, Lists) ->
    #{request := #{body := Body} = Request} = Ctx,
    case byte_size(Body) > Bytes of
        true -> {error, 413};
        false ->
            case media_type(maps:get(headers, Request)) of
                "application/x-www-form-urlencoded" ->
                    case zev_query:parse_form(Body, Bytes, Fields, Lists) of
                        {ok, Values} -> {ok, Values};
                        {error, _} -> {error, 400}
                    end;
                _ -> {error, 415}
            end
    end.

-doc "Parses a JSON request with default limits. Equivalent to `json_body(Ctx, #{})`.".
-spec json_body(context()) -> {ok, json:decode_value()} | {error, 400 | 413 | 415}.
json_body(Ctx) -> json_body(Ctx, #{}).
-doc """
Parses an `application/json` request body with OTP `json:decode/1`.

Returns `{ok, Value}` for any JSON value: objects become maps with binary keys,
arrays become lists, strings become UTF-8 binaries, numbers become numbers,
and JSON booleans/null become `true`, `false`, or `null`. Duplicate object keys
follow OTP's decoder behavior: the first value wins. No atoms are created from
object keys. Application validation and authorization belong to the caller;
this function does not construct a response or modify the context.

Options: `max_bytes` (65,536), a nonnegative integer. Invalid or unknown options
raise `{invalid_option, json_body, Key, Reason}` before the request is inspected.

Errors: `{error, 413}` when the complete body exceeds `max_bytes`, checked
before its content type or encoding; `{error, 415}` for a missing or unsupported
content type; `{error, 400}` for malformed JSON/UTF-8, an empty body, or trailing
non-whitespace content. Surrounding JSON whitespace is accepted.

The media type is case-insensitive and may have surrounding spaces/tabs.
Parameters are ignored, including `charset`: the body must always be UTF-8.
Other media types, including `application/*+json`, are unsupported.

The adapter has already buffered the complete body when this parser runs. Set
the adapter's own ingress limit to bound bytes read and buffered from clients;
`max_bytes` only bounds bodies accepted for decoding here.
""".
-spec json_body(context(), #{max_bytes => non_neg_integer()}) ->
    {ok, json:decode_value()} | {error, 400 | 413 | 415}.
json_body(Ctx, Options) ->
    zev_options:allowed(Options, [max_bytes], json_body),
    MaxBytes = zev_options:limit(Options, max_bytes, 65536, json_body),
    #{request := #{headers := Headers, body := Body}} = Ctx,
    case byte_size(Body) > MaxBytes of
        true -> {error, 413};
        false ->
            case media_type(Headers) of
                "application/json" ->
                    try json:decode(Body) of
                        Value -> {ok, Value}
                    catch
                        error:_ -> {error, 400}
                    end;
                _ -> {error, 415}
            end
    end.

%% Header bytes need not be valid UTF-8, which `string` requires of a binary.
%% A byte list is always valid input, and only ASCII matches a media type.
media_type(Headers) ->
    ContentType = maps:get(<<"content-type">>, Headers, <<>>),
    [MediaType | _] = binary:split(ContentType, <<";">>),
    string:lowercase(string:trim(binary_to_list(MediaType), both, " \t")).

-doc "Parses URL query fields with default limits. Equivalent to `query(Ctx, #{})`.".
-spec query(context()) -> {ok, #{binary() => binary()}} | {error, 400 | 414}.
query(Ctx) -> query(Ctx, #{}).
-doc """
Parses the raw query into `{ok, Fields}` with binary keys/values. Bare flags
have empty values; absent/empty queries return `{ok, #{}}`. An empty pair, as
in `q=Ada&` or `q=Ada&&page=2`, is skipped.

Options: `max_bytes` (8192), `max_fields` (128), and `duplicates` (`reject` or
`list`, default `reject`). Limits are nonnegative integers. With `list`, every
value is a list of binaries preserving occurrence order.

Errors: `{error, 414}` for excess bytes; `{error, 400}` for malformed encoding,
excess fields, or rejected duplicates. Invalid/unknown options raise
`{invalid_option, query, Key, Reason}`.
""".
-spec query(context(), zev_query:options()) -> {ok, zev_query:fields()} | {error, 400 | 414}.
query(#{request := Request}, Options) ->
    case zev_query:parse(maps:get(query_string, Request, <<>>), Options) of
        {ok, Fields} -> {ok, Fields};
        {error, too_large} -> {error, 414};
        {error, _} -> {error, 400}
    end.

-doc """
Adds/replaces a header and validates the response. Names must be nonempty
lowercase HTTP token binaries; binary values allow no controls except tab.
Transport headers such as `content-length` and `connection`, and `set-cookie`,
are forbidden. Invalid headers raise `invalid_response_header`.
Use `cookie/4` for cookies.
""".
-spec header(binary(), binary(), response()) -> response().
header(Name, Value, #{headers := Headers} = Response) ->
    validate(Response#{headers => Headers#{Name => Value}}).

-doc """
Adds/replaces a cookie by binary name and validates the response. Name/value
must contain valid cookie characters. Options: `path` (absolute binary path),
`max_age` (0..34560000 seconds; 0 expires), `http_only`/`secure` (booleans), and
`same_site` (`strict`, `lax`, or `none`).

Cookies remain separate from headers for individual Set-Cookie fields. Invalid
cookies raise `invalid_cookie`; invalid/unknown options raise `{invalid_option, cookie, Key, Reason}`.
""".
-spec cookie(binary(), binary(), map(), response()) -> response().
cookie(Name, Value, Options, Response) ->
    Cookies = maps:get(cookies, Response, #{}),
    validate(Response#{cookies => Cookies#{Name => {Value, Options}}}).

-doc """
Returns the binary-named capture from `Ctx.params`; absence raises `{badkey, Name}`.
""".
-spec param(binary(), context()) -> binary().
param(Name, #{params := Params}) -> maps:get(Name, Params).

-doc """
Sets/replaces `Key` in `Ctx.state` with `Value`. Changes are request-local, without
session persistence or shared-state mutation.
""".
-spec assign(term(), term(), context()) -> context().
assign(Key, Value, #{state := State} = Ctx) ->
    Ctx#{state => State#{Key => Value}}.

-doc """
Wraps a handler with middleware. The first is outermost: request first, response
last. Calls are explicit and synchronous; middleware may return without calling
`Next`. An empty list returns the original handler.
""".
-spec pipeline([middleware()], handler()) -> handler().
pipeline(Middleware, Handler) when is_function(Handler, 1) ->
    lists:foldr(fun(M, Next) when is_function(M, 2) ->
        fun(Request) -> M(Request, Next) end
    end, Handler, Middleware).

-doc """
Checks status, headers, cookies, optional SSE metadata, and byte iodata; returns
the same map. Statuses 204/205/304 require an empty body (`body_not_allowed`).
Only a WebSocket handoff can use status 101. It must have an empty body
and cannot also stream events.
Transport framing/connection headers and `set-cookie` are forbidden; cookies
use the separate cookie map.

Other errors: `invalid_response`, `invalid_response_header`, `invalid_cookie`,
`{invalid_option, cookie, Key, Reason}`, and `badarg` for invalid iodata. Does not flatten or escape.
""".
-spec validate(response()) -> response().
validate(#{status := Status, headers := Headers, body := Body} = Response)
    when is_integer(Status), (Status =:= 101 orelse Status >= 200), Status =< 599, is_map(Headers) ->
    case {Status, maps:find(websocket, Response)} of
        {101, {ok, {Module, _}}} when is_atom(Module), Body =:= <<>>,
                                      not is_map_key(stream, Response) -> ok;
        {101, _} -> error(invalid_response);
        {_, error} -> ok;
        _ -> error(invalid_response)
    end,
    maps:foreach(fun validate_header/2, Headers),
    maps:foreach(fun validate_cookie/2, maps:get(cookies, Response, #{})),
    case maps:is_key(stream, Response) of true -> zev_sse:validate(Response); false -> ok end,
    Size = iolist_size(Body),
    case (Status =:= 204 orelse Status =:= 205 orelse Status =:= 304)
        andalso Size =/= 0 of
        true -> error(body_not_allowed);
        false -> Response
    end;
validate(_) -> error(invalid_response).

validate_header(Name, Value) when is_binary(Name), is_binary(Value), byte_size(Name) > 0 ->
    %% Framing and connection management belong to the server adapter.
    Reserved = lists:member(Name, [<<"content-length">>, <<"transfer-encoding">>,
        <<"connection">>, <<"keep-alive">>, <<"upgrade">>, <<"trailer">>,
        <<"te">>, <<"proxy-authenticate">>, <<"proxy-authorization">>, <<"set-cookie">>]),
    case not Reserved andalso header_name(Name) andalso header_value(Value) of
        true -> ok;
        false -> error(invalid_response_header)
    end;
validate_header(_, _) -> error(invalid_response_header).

header_name(<<C, Rest/binary>>) when C >= $a, C =< $z; C >= $0, C =< $9; C =:= $- ->
    header_name(Rest);
header_name(<<C, Rest/binary>>) ->
    lists:member(C, "!#$%&'*+.^_`|~") andalso header_name(Rest);
header_name(<<>>) -> true.

header_value(<<C, Rest/binary>>) when C =:= 9; C >= 32, C =/= 127 ->
    header_value(Rest);
header_value(<<>>) -> true;
header_value(_) -> false.

validate_cookie(Name, {Value, Options}) when is_binary(Name), byte_size(Name) > 0,
    is_binary(Value) ->
    ValidName = lists:all(fun(C) ->
        (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse lists:member(C, "!#$%&'*+-.^_`|~")
    end, binary_to_list(Name)),
    ValidValue = lists:all(fun(C) ->
        C >= 33 andalso C =< 126 andalso not lists:member(C, [$\", $,, $;, $\\])
    end, binary_to_list(Value)),
    case ValidName andalso ValidValue of
        true ->
            zev_options:allowed(Options, [path, max_age, http_only, secure, same_site], cookie),
            maps:foreach(fun validate_cookie_option/2, Options);
        false -> error(invalid_cookie)
    end;
validate_cookie(_, _) -> error(invalid_cookie).

validate_cookie_option(path, <<"/", _/binary>> = Path) ->
    case lists:all(fun(C) -> C >= 32 andalso C =< 126 andalso C =/= $; end, binary_to_list(Path)) of
        true -> ok;
        false -> error({invalid_option, cookie, path, invalid_path})
    end;
validate_cookie_option(max_age, Age) when is_integer(Age), Age >= 0, Age =< 34560000 -> ok;
validate_cookie_option(http_only, Bool) when is_boolean(Bool) -> ok;
validate_cookie_option(secure, Bool) when is_boolean(Bool) -> ok;
validate_cookie_option(same_site, Site) when Site =:= strict; Site =:= lax; Site =:= none -> ok;
validate_cookie_option(Key, _) -> error({invalid_option, cookie, Key, invalid_value}).
