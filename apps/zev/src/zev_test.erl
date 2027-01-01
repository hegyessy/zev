-module(zev_test).
-moduledoc """
Socket-free application journeys with an explicit, immutable cookie jar.

Use `with_app/3` to compile an application with an isolated memory session
store, or `new/2` with a handler you already compiled. Each request returns
`{Response, NextClient}`; pass that client into the next action. Responses are
ordinary `zev_http` maps, including their original status, headers and cookies.
No request follows redirects or refreshes a form automatically.

This is a single-origin application test helper, not a browser: cookies must
explicitly have `path => ~"/"`. Secure cookies are sent only for HTTPS origins,
replacement and `max_age => 0` removal are supported, and elapsed expiry,
SameSite policy, JavaScript and browser form controls are not simulated.
Use real browser and HTTP tests for those transport and browser boundaries.
""".
-compile(warn_missing_doc).
-export([new/2, with_app/3, request/4, get/2, form/2, submit/3,
    follow/3, body/1, cookies/1, origin/1]).
-export_type([client/0, form/0]).

-doc "An immutable compiled handler, origin, and independent root-cookie jar.".
-opaque client() :: #{app := zev_web:app(), origin := binary(),
    cookies := #{binary() => {binary(), map()}}}.
-doc "An immutable snapshot of one selected form's hidden fields and destination.".
-type form() :: #{method := get | post, action := binary(),
    fields := #{binary() => binary()}}.

-doc """
Creates an empty client for a compiled handler and exact HTTP(S) origin without
a trailing slash or path. Starts nothing. Independent calls create independent
jars even when they share a handler. Invalid arguments raise
`{invalid_test_client, invalid_handler_or_origin}`.

Like a browser, the client leaves out a scheme's default port:
`https://app.test:443` sends `origin: https://app.test`.
""".
-spec new(zev_web:app(), binary()) -> client().
new(App, Origin) when is_function(App, 1) ->
    case zev_origin:valid(Origin) of
        %% Send what a browser would: it never writes a scheme's default port.
        true -> #{app => App, origin => zev_origin:canonical(Origin), cookies => #{}};
        false -> error({invalid_test_client, invalid_handler_or_origin})
    end;
new(_, _) -> error({invalid_test_client, invalid_handler_or_origin}).

-doc """
Compiles `Module` and calls `Fun(Client)`, returning its result. Defaults to
`port => 0` and `request_log => false`; explicit overrides follow
`zev:compile/2`. Starts no listener, application workers, or OTP applications.
Start application dependencies normally before calling this function.

When sessions are enabled with the default `memory` store, creates an unnamed
empty store using the configured memory limits and stops it after compilation
or the callback, including exceptions. No session modules are loaded when
sessions are disabled; their client origin is `https://app.test`.

An inherited custom session store is rejected with
`{invalid_test_client, inherited_session_store}`. To use a caller-owned test
store, supply `sessions => #{store => {Adapter, Reference}, ...}` explicitly;
it is never stopped. Session overrides replace the complete session map.
An unresolved `sessions.origin => development` uses the deterministic origin
`http://127.0.0.1` without a listener or enabling development-server mode.
Explicit origins, including an `APP_ORIGIN` override, retain their settings.
Application data stores remain caller-owned: configure a disposable test store
in an outer fixture before calling this function. It never starts application
children or selects, clears, or removes application databases.
""".
-spec with_app(module(), map(), fun((client()) -> Result)) -> Result.
with_app(Module, Overrides, Fun) when is_map(Overrides), is_function(Fun, 1) ->
    Settings = maps:merge(#{port => 0, request_log => false}, Overrides),
    Config = zev:config(Module, Settings),
    case maps:get(sessions, Config) of
        false -> Fun(new(zev:compile(Module, Settings), ~"https://app.test"));
        Sessions0 ->
            Sessions = case Sessions0 of
                #{origin := development} -> Sessions0#{origin => ~"http://127.0.0.1"};
                _ -> Sessions0
            end,
            with_sessions(Module, Settings, Config#{sessions => Sessions}, Sessions, Fun)
    end.

with_sessions(Module, Settings, Config, Sessions, Fun) ->
    Origin = maps:get(origin, Sessions),
    case maps:get(store, Sessions, memory) of
        memory ->
            {ok, Store} = zev_session_memory:start_link(maps:get(memory, Sessions, #{})),
            try
                Isolated = (maps:remove(memory, Sessions))#{store => {zev_session_memory, Store}},
                Fun(new(zev:compile(Module, Config#{sessions => Isolated}), Origin))
            after stop_owned(Store) end;
        {_Adapter, _Reference} ->
            case maps:get(sessions, Settings, false) of
                #{store := {_ExplicitAdapter, _ExplicitReference}} ->
                    Fun(new(zev:compile(Module, Config), Origin));
                _ -> error({invalid_test_client, inherited_session_store})
            end
    end.

stop_owned(Store) ->
    try gen_server:stop(Store) catch exit:{noproc, _} -> ok end.

-doc """
Runs one request and returns `{Response, NextClient}`. `Target` is a root-relative
binary path with an optional raw query; external and protocol-relative URLs and
fragments raise `{invalid_test_client, invalid_target}`. Query bytes are split
at the first `?`, without decoding or normalization. An explicit `query_string`
field replaces the target's query.

`Fields` has the same meaning as `zev_web:request/3`. The jar supplies a lowercase
`cookie` header only when that header is absent. An explicit header, including
`<<>>`, replaces it completely. No origin, content type, token or body is added
or repaired. Use this path for missing/wrong tokens, wrong origins, malformed
encoding and stale requests. Method/path are supplied by the first arguments,
as in `zev_web:request/3`; request headers remain caller-normalized.

Response cookies replace by name; `max_age => 0` deletes. Every response cookie
must explicitly use `path => ~"/"`, otherwise raises
`{invalid_test_client, unsupported_cookie_path}` rather than simulating scopes
incorrectly. Positive cookie expiry is not advanced by this helper.
""".
-spec request(client(), atom() | binary(), binary(), map()) ->
    {zev_http:response(), client()}.
request(#{app := App} = Client, Method, Target, Fields) when is_map(Fields) ->
    {Path, Query} = target(Target),
    Headers = maps:get(headers, Fields, #{}),
    WithCookie = case is_map(Headers) andalso not maps:is_key(~"cookie", Headers) of
        true -> cookie_header(Client, Headers);
        false -> Headers
    end,
    Request = zev_web:request(Method, Path,
        (maps:merge(#{query_string => Query}, Fields))#{headers => WithCookie}),
    Response = zev_web:handle(App, Request),
    {Response, update_cookies(Client, Response)}.

-doc "Runs a GET with the current cookie jar; equivalent to `request(Client, get, Target, #{})`.".
-spec get(client(), binary()) -> {zev_http:response(), client()}.
get(Client, Target) -> request(Client, get, Target, #{}).

-doc """
Extracts the unique explicitly closed form whose `action` exactly equals
`Action`, returning its `get` or `post` method, action, and enabled hidden fields.
Editable controls are not copied; supply their intended values to `submit/3`.
Fields are a snapshot: later responses never refresh its token or revision.
This function submits nothing.

Supports case-insensitive tag/attribute names, quoted or unquoted attributes,
and URL-encoded forms. Form and hidden-field attributes decode common named HTML entities and
semicolon-terminated numeric references exactly once; source CRLF/CR becomes
LF. Comments and raw-text contents (including script, style, textarea and
iframe) do not supply forms or hidden inputs. Disabled and unnamed hidden
inputs are omitted.

Missing or ambiguous actions raise `{invalid_test_form, form_not_found}` or
`{invalid_test_form, ambiguous_form}`. Malformed/nested/unclosed forms, duplicate
attributes or hidden names, unsupported methods/encodings, invalid UTF-8/NUL,
and unsupported entity references raise `{invalid_test_form, Reason}`. The
scripting-dependent `noscript` and open-ended `plaintext` elements are rejected.
Templates and inputs with explicit `form` ownership anywhere in the document, and disabled
fieldsets inside the selected form, are rejected rather than approximated.
""".
-spec form(zev_http:response(), binary()) -> form().
form(Response, Action) -> zev_test_form:extract(body(Response), Action).

-doc """
Submits an extracted form with binary-named, binary-valued `Values` overriding
its hidden fields, including an explicitly replaced token or stale revision.
Normalizes CR/LF line endings in names and values to CRLF, then encodes once
with OTP's URL form encoder. Performs exactly one request; does not fetch the
form again or follow a redirect.

POST adds this client's Origin and URL-encoded content type. GET replaces the
action's query with the submitted fields; preserve parameters as hidden fields
or explicit values. For intentionally missing
tokens, wrong Origin, missing content type, or malformed bodies, use
`request/4` with the exact headers/body instead. Neither path bypasses middleware.
Invalid form/field arguments raise `{invalid_test_client, invalid_form}`.
""".
-spec submit(client(), form(), #{binary() => binary()}) ->
    {zev_http:response(), client()}.
submit(#{origin := Origin} = Client,
    #{method := Method, action := Action, fields := Hidden}, Values)
    when (Method =:= get orelse Method =:= post), is_map(Hidden), is_map(Values) ->
    Fields = maps:merge(Hidden, Values),
    case lists:all(fun({K, V}) -> is_binary(K) andalso is_binary(V) end, maps:to_list(Fields)) of
        true ->
            Pairs = [{form_line_endings(K), form_line_endings(V)} ||
                {K, V} <- lists:sort(maps:to_list(Fields))],
            Encoded = iolist_to_binary(uri_string:compose_query(Pairs)),
            case Method of
                post -> request(Client, post, Action, #{body => Encoded, headers => #{
                    ~"origin" => Origin, ~"content-type" => ~"application/x-www-form-urlencoded"}});
                get -> request(Client, get, Action, #{query_string => Encoded})
            end;
        false -> error({invalid_test_client, invalid_form})
    end;
submit(_, _, _) -> error({invalid_test_client, invalid_form}).

form_line_endings(Text) ->
    LF = binary:replace(binary:replace(Text, <<"\r\n">>, <<"\n">>, [global]),
        <<"\r">>, <<"\n">>, [global]),
    binary:replace(LF, <<"\n">>, <<"\r\n">>, [global]).

-doc """
Explicitly follows at most `Limit` redirects, returning `{FinalResponse, Client}`.
301, 302 and 303 are followed with GET; these rules intentionally cover
post/redirect/get journeys. Only root-relative destinations are accepted.
307/308 raise `{invalid_test_client, redirect_replay_required}`: construct the
replayed request explicitly rather than accidentally repeating a mutation.

The original response stays available to its caller. A redirect with no budget
raises `{invalid_test_client, redirect_limit}`; a nonredirect is returned even
with limit zero. Missing Location raises
`{invalid_test_client, missing_redirect_location}`. No automatic following
occurs in other functions.
""".
-spec follow(client(), zev_http:response(), non_neg_integer()) ->
    {zev_http:response(), client()}.
follow(Client, #{status := Status} = Response, Limit) when is_integer(Limit), Limit >= 0 ->
    case Status of
        Replay when Replay =:= 307; Replay =:= 308 ->
            error({invalid_test_client, redirect_replay_required});
        Redirect when Redirect =:= 301; Redirect =:= 302; Redirect =:= 303 ->
            case Limit of
                0 -> error({invalid_test_client, redirect_limit});
                _ ->
                    Location = case maps:find(~"location", maps:get(headers, Response)) of
                        {ok, Value} -> Value;
                        error -> error({invalid_test_client, missing_redirect_location})
                    end,
                    {Next, Client1} = get(Client, Location),
                    follow(Client1, Next, Limit - 1)
            end;
        _ -> {Response, Client}
    end.

-doc "Flattens a response's byte iodata body without HTML decoding or other changes.".
-spec body(zev_http:response()) -> binary().
body(#{body := Body}) -> iolist_to_binary(Body).

-doc """
Returns the origin this client sends with same-origin test requests: the
configured one, without a scheme's default port.
""".
-spec origin(client()) -> binary().
origin(#{origin := Origin}) -> Origin.

-doc "Returns current binary cookie names/values for assertions; does not expose cookie options.".
-spec cookies(client()) -> #{binary() => binary()}.
cookies(#{cookies := Cookies}) -> maps:map(fun(_, {Value, _}) -> Value end, Cookies).

target(<<"/", Rest/binary>> = Target) ->
    case Rest of
        <<"/", _/binary>> -> error({invalid_test_client, invalid_target});
        _ ->
            case binary:match(Target, ~"#") of
                nomatch -> case binary:split(Target, ~"?") of
                    [Path] -> {Path, <<>>};
                    [Path, Query] -> {Path, Query}
                end;
                _ -> error({invalid_test_client, invalid_target})
            end
    end;
target(_) -> error({invalid_test_client, invalid_target}).

cookie_header(#{origin := Origin, cookies := Cookies}, Headers) ->
    HTTPS = case Origin of <<"https://", _/binary>> -> true; _ -> false end,
    Pairs = [<<Name/binary, "=", Value/binary>> || {Name, {Value, Options}} <-
        lists:sort(maps:to_list(Cookies)), HTTPS orelse not maps:get(secure, Options, false)],
    case Pairs of
        [] -> Headers;
        _ -> Headers#{~"cookie" => iolist_to_binary(lists:join(~"; ", Pairs))}
    end.

update_cookies(#{cookies := Cookies} = Client, Response) ->
    Next = maps:fold(fun(Name, {Value, Options}, Acc) ->
        case maps:get(path, Options, undefined) of
            ~"/" -> ok;
            _ -> error({invalid_test_client, unsupported_cookie_path})
        end,
        case maps:get(max_age, Options, undefined) of
            0 -> maps:remove(Name, Acc);
            _ -> Acc#{Name => {Value, Options}}
        end
    end, Cookies, maps:get(cookies, Response, #{})),
    Client#{cookies => Next}.
