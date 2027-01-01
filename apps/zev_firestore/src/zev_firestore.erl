-module(zev_firestore).
-moduledoc """
Stores JSON documents in one Cloud Firestore collection through its REST API.

A client names a project, a collection in the project's default database and
how to reach Firestore. It is a plain value: build it once with `new/1` and
share it between processes. Each call opens one connection, sends one request
and closes the connection.

```erlang
Client = zev_firestore:new(#{project => ~"demo-zev", collection => ~"notes",
                             emulator_port => 8080}),
{ok, #{revision := First}} = zev_firestore:create(Client, ~"fika", #{~"title" => ~"Fika"}),
{ok, #{data := Data}} = zev_firestore:get(Client, ~"fika"),
{ok, #{revision := Second}} =
    zev_firestore:replace(Client, ~"fika", First, Data#{~"done" => true}),
{error, conflict} = zev_firestore:delete(Client, ~"fika", First),
ok = zev_firestore:delete(Client, ~"fika", Second),
not_found = zev_firestore:get(Client, ~"fika").
```

## Revisions

Every stored document carries a revision: an opaque binary that Firestore
changes whenever the document changes. `replace/4` and `delete/3` take the
revision you last read and Firestore applies the write only if the document
still has it. When someone else wrote first, or the document is gone, the
call returns `{error, conflict}`: read the document again and decide what to
do. `create/3` only succeeds when no document has that ID. Firestore checks
these conditions itself, so two competing changes to the same revision cannot both win. A replace that
changes nothing may keep the same revision.

## Data

A document is a map with binary keys, in the shape `json:decode/1` returns.
Values are `null`, booleans, integers that fit in 64 signed bits, floats,
UTF-8 binaries, lists and nested maps. A list cannot sit directly inside
another list, nesting stops at 20 levels, and a field name is 1 to 1500 bytes
of UTF-8 that is not wrapped in double underscores such as `__name__`.
`replace/4` swaps the whole document; fields you leave out are removed.

Documents written by other programs can hold Firestore types that JSON has
no place for, such as timestamps, bytes, references and geographic points.
Reading one returns `{error, unsupported}` instead of guessing a conversion.

## Errors

Failures are `{error, Reason}` where `Reason` is always one of these atoms.
No reason ever contains a token, a document or text from Firestore.

| Reason | Meaning |
| --- | --- |
| `invalid` | An argument broke the rules above, or Firestore rejected the request. Nothing was sent in the first case. |
| `conflict` | The document exists already (`create/3`), or the revision is stale or the document is missing (`replace/4`, `delete/3`). |
| `not_found` | The project or database does not exist (`create/3`). |
| `unauthorized` | The token function failed or returned an unusable token, or Firestore refused the token. |
| `forbidden` | The token is not allowed to use this collection. |
| `busy` | Firestore is rate limiting or the document is under contention. Nothing was written. |
| `unsupported` | The stored document uses types outside JSON. |
| `unavailable` | No connection, a timeout, a redirect or a server error. |
| `invalid_response` | The reply was cut short or was not the expected document. |
| `response_too_large` | The reply exceeded the size bound. |

The adapter never sends a request twice and never follows a redirect. After
`unavailable`, `invalid_response` or `response_too_large` on a write, the
write may or may not have happened. Read the document to find out.
""".
-compile(warn_missing_doc).
-export([new/1, get/2, create/3, replace/4, delete/3]).
-export_type([client/0, data/0, value/0, document/0, failure/0]).

-define(MAX_NAME, 1500).
-define(MAX_DEPTH, 20).
-define(MAX_TOKEN, 8192).

-doc "Opaque reusable settings: project, collection, endpoint, credential and limits.".
-opaque client() :: map().
-doc "A JSON value. Binaries are UTF-8 text; integers fit in 64 signed bits.".
-type value() :: null | boolean() | integer() | float() | binary() | [value()] | data().
-doc "The fields of a document, keyed by field name.".
-type data() :: #{binary() => value()}.
-doc "A stored document and the revision to pass to the next `replace/4` or `delete/3`.".
-type document() :: #{data := data(), revision := binary()}.
-doc "A rejected or failed call. See the module's Errors section.".
-type failure() :: {error, invalid | conflict | not_found | unauthorized | forbidden | busy
                         | unsupported | unavailable | invalid_response | response_too_large}.

-doc """
Builds a reusable client without contacting Firestore.

Required in both modes: `project`, a Google Cloud project ID (6 to 30
lowercase letters, digits and hyphens), and `collection`, the ID of one
top-level collection. The client always uses the project's default database.

Choose exactly one way to reach Firestore:

- `emulator_port`: the port of a Firestore emulator on this machine. The
  client speaks plain HTTP to `127.0.0.1` only and authenticates as the
  emulator's `owner`. The project must start with `demo-`, the prefix Google
  reserves for projects that exist only in emulators.
- `token`: a function of no arguments returning an OAuth 2.0 access token as
  a binary. The client speaks HTTPS to `firestore.googleapis.com` only,
  verifying the certificate and hostname against the system's certificate
  authorities. The function runs once per request, so it can return a
  refreshed token; keep it fast, because it is not covered by `timeout`.

Optional positive integers: `timeout` (5000 ms for one complete request) and
`max_body` (1048576 bytes, the largest encoded commit this client sends.
Firestore itself stops at about 1 MiB). Replies may be twice `max_body`.

Invalid configuration raises `{invalid_option, firestore, Key, Reason}`.
`Key` names the setting and `Reason` its requirement; neither contains the
supplied value. Unknown keys raise `options, unknown_keys`.
""".
-spec new(map()) -> client().
new(Config) when is_map(Config) ->
    Allowed = [project, collection, emulator_port, token, timeout, max_body],
    require(map_size(maps:without(Allowed, Config)) =:= 0, options, unknown_keys),
    Project = required(Config, project),
    require(valid_project(Project), project, expected_project_id),
    Collection = required(Config, collection),
    require(valid_id(Collection), collection, expected_collection_id),
    Timeout = maps:get(timeout, Config, 5000),
    MaxBody = maps:get(max_body, Config, 1048576),
    require(is_integer(Timeout) andalso Timeout > 0, timeout, expected_positive_integer),
    require(is_integer(MaxBody) andalso MaxBody > 0, max_body, expected_positive_integer),
    {Endpoint, Token} = endpoint(Config, Project),
    Root = <<"projects/", Project/binary, "/databases/(default)/documents">>,
    %% Replies repeat the document with its name and timestamps, so they need headroom.
    #{endpoint => Endpoint, token => Token,
      path => <<"/v1/", Root/binary, $/, (uri_string:quote(Collection))/binary>>,
      commit => <<"/v1/", Root/binary, ":commit">>,
      name => <<Root/binary, $/, Collection/binary>>,
      timeout => Timeout, max_body => MaxBody, max_response => 2 * MaxBody};
new(_) -> invalid(options, expected_map).

endpoint(#{emulator_port := Port} = Config, Project) ->
    require(not maps:is_key(token, Config), emulator_port, {conflicts_with, token}),
    require(is_integer(Port) andalso Port > 0 andalso Port < 65536, emulator_port, expected_port),
    require(demo(Project), project, expected_demo_project),
    {{emulator, Port}, fun() -> ~"owner" end};
endpoint(#{token := Token}, _) ->
    require(is_function(Token, 0), token, expected_zero_arity_fun),
    {production, Token};
endpoint(_, _) -> invalid(token, required).

demo(<<"demo-", _/binary>>) -> true;
demo(_) -> false.

required(Config, Key) ->
    case maps:find(Key, Config) of
        {ok, Value} -> Value;
        error -> invalid(Key, required)
    end.
require(true, _, _) -> ok;
require(false, Key, Reason) -> invalid(Key, Reason).
invalid(Key, Reason) -> error({invalid_option, firestore, Key, Reason}, []).

-doc """
Reads the document with this ID.

Returns `{ok, #{data => Data, revision => Revision}}`, or `not_found` when no
such document exists. `Id` is 1 to 1500 bytes of UTF-8 without `/`; it cannot
be `.` or `..`, or be wrapped in double underscores.
""".
-spec get(client(), binary()) -> {ok, document()} | not_found | failure().
get(Client, Id) -> call(get, Client, Id, undefined, undefined).

-doc """
Stores a new document under this ID.

Returns the stored document with its first revision, or `{error, conflict}`
when a document with this ID already exists; the existing one is untouched.
""".
-spec create(client(), binary(), data()) -> {ok, document()} | failure().
create(Client, Id, Data) -> call(create, Client, Id, undefined, Data).

-doc """
Replaces the whole document, provided it still has `Revision`.

Returns the stored document with its new revision. `{error, conflict}` means
the document changed or was deleted since `Revision` was read; it is untouched.
""".
-spec replace(client(), binary(), binary(), data()) -> {ok, document()} | failure().
replace(Client, Id, Revision, Data) -> call(replace, Client, Id, Revision, Data).

-doc """
Deletes the document, provided it still has `Revision`.

Returns `ok`. `{error, conflict}` means the document changed or was already
deleted since `Revision` was read.
""".
-spec delete(client(), binary(), binary()) -> ok | failure().
delete(Client, Id, Revision) -> call(delete, Client, Id, Revision, undefined).

call(Op, Client, Id, Revision, Data) ->
    try
        true = valid_id(Id),
        Name = <<(maps:get(name, Client))/binary, $/, Id/binary>>,
        {Verb, Target, Payload} = prepare(Op, Client, Id, Name, Revision, Data),
        %% Validate all arguments before asking for an access token.
        Token = bearer(Client),
        {Name, zev_firestore_http:request(Client, Verb, Target, Token, Payload)}
    of
        {DocumentName, Reply} -> result(Op, DocumentName, Data, Reply)
    catch
        throw:unauthorized -> {error, unauthorized};
        _:_ -> {error, invalid}
    end.

prepare(get, #{path := Path}, Id, _, _, _) ->
    {~"GET", [Path, $/, uri_string:quote(Id)], <<>>};
prepare(Op, #{commit := Target, max_body := Max}, _, Name, Revision, Data) ->
    %% A one-write commit keeps the precondition in the JSON body. The emulator
    %% can otherwise interpret an updateTime query parameter as time zero.
    Condition = case Op of
        create -> #{exists => false};
        _ -> true = valid_revision(Revision), #{updateTime => Revision}
    end,
    Action = case Op of
        delete -> #{delete => Name};
        _ -> #{update => #{name => Name, fields => fields(Data, 1)}}
    end,
    Body = iolist_to_binary(json:encode(#{writes => [Action#{currentDocument => Condition}]})),
    true = byte_size(Body) =< Max,
    {~"POST", Target, Body}.

bearer(#{token := Fun}) ->
    try Fun() of
        Token when is_binary(Token), byte_size(Token) =< ?MAX_TOKEN ->
            case re:run(Token, ~S"\A[A-Za-z0-9._~+/-]+=*\z", [{capture, none}]) of
                match -> Token;
                nomatch -> throw(unauthorized)
            end;
        _ -> throw(unauthorized)
    catch _:_ -> throw(unauthorized) end.

result(get, Name, _, {ok, 200, Body}) -> document(Name, Body);
result(Op, _, Data, {ok, 200, Body}) ->
    try
        #{~"writeResults" := [Write], ~"commitTime" := Time} = json:decode(Body),
        true = valid_revision(Time),
        case Op of
            delete when Write =:= #{} -> ok;
            _ when Op =/= delete ->
                #{~"updateTime" := Revision} = Write,
                true = valid_revision(Revision),
                {ok, #{data => Data, revision => Revision}}
        end
    catch _:_ -> {error, invalid_response} end;
result(Op, _, _, {ok, Status, Body}) when Status >= 400 ->
    case {Op, Status, status(Body)} of
        {get, 404, ~"NOT_FOUND"} -> not_found;
        {_, _, Error} -> {error, reason(Op, Status, Error)}
    end;
result(_, _, _, {ok, _, _}) -> {error, invalid_response};
result(_, _, _, {error, Reason}) -> {error, Reason}.

%% Only the machine-readable status is read; Firestore's message is discarded.
status(Body) ->
    try json:decode(Body) of
        #{~"error" := #{~"status" := Status}} when is_binary(Status) -> Status;
        _ -> undefined
    catch _:_ -> undefined end.

reason(get, 400, _) -> invalid;
reason(_, 400, ~"FAILED_PRECONDITION") -> conflict;
reason(_, 400, _) -> invalid;
reason(_, 401, _) -> unauthorized;
reason(_, 403, _) -> forbidden;
%% A revision of a document that no longer exists is stale.
reason(Op, 404, ~"NOT_FOUND") when Op =:= replace; Op =:= delete -> conflict;
reason(create, 404, ~"NOT_FOUND") -> not_found;
reason(_, 409, ~"ABORTED") -> busy;
reason(create, 409, ~"ALREADY_EXISTS") -> conflict;
reason(_, 429, _) -> busy;
reason(_, _, _) -> unavailable.

document(Name, Bytes) ->
    try
        #{~"name" := Name, ~"updateTime" := Revision} = Document = json:decode(Bytes),
        true = valid_revision(Revision),
        {ok, #{data => plain_fields(maps:get(~"fields", Document, #{})), revision => Revision}}
    catch
        throw:unsupported -> {error, unsupported};
        _:_ -> {error, invalid_response}
    end.

%% JSON data to Firestore's typed values.

fields(Map, Depth) when is_map(Map) ->
    maps:map(fun(Name, Value) -> true = valid_name(Name), value(Value, Depth) end, Map).

value(null, _) -> #{~"nullValue" => null};
value(Boolean, _) when is_boolean(Boolean) -> #{~"booleanValue" => Boolean};
value(Integer, _) when is_integer(Integer), Integer >= -(1 bsl 63), Integer < (1 bsl 63) ->
    #{~"integerValue" => integer_to_binary(Integer)};
value(Float, _) when is_float(Float) -> #{~"doubleValue" => Float};
value(Text, _) when is_binary(Text) ->
    true = utf8(Text),
    #{~"stringValue" => Text};
value(List, Depth) when is_list(List), Depth < ?MAX_DEPTH ->
    #{~"arrayValue" => #{~"values" => [item(Item, Depth + 1) || Item <- List]}};
value(Map, Depth) when is_map(Map), Depth < ?MAX_DEPTH ->
    #{~"mapValue" => #{~"fields" => fields(Map, Depth + 1)}}.

%% Firestore rejects a list placed directly inside another list.
item(Item, Depth) when not is_list(Item) -> value(Item, Depth).

%% Firestore's typed values back to JSON data.

plain_fields(Fields) when is_map(Fields) ->
    maps:map(fun(Name, Value) ->
        %% Reserved names mark values such as vectors that could not be written back.
        case reserved(Name) of
            true -> throw(unsupported);
            false -> plain(Value)
        end
    end, Fields).

plain(Value) when map_size(Value) =:= 1 ->
    [Typed] = maps:to_list(Value),
    typed(Typed).

typed({~"nullValue", null}) -> null;
typed({~"booleanValue", Boolean}) when is_boolean(Boolean) -> Boolean;
typed({~"integerValue", Digits}) when is_binary(Digits), byte_size(Digits) =< 20 ->
    Integer = binary_to_integer(Digits),
    true = Integer >= -(1 bsl 63) andalso Integer < (1 bsl 63),
    Integer;
typed({~"doubleValue", Float}) when is_float(Float) -> Float;
typed({~"doubleValue", Integer}) when is_integer(Integer) -> float(Integer);
typed({~"stringValue", Text}) when is_binary(Text) -> Text;
typed({~"arrayValue", #{} = Array}) -> lists:map(fun plain/1, maps:get(~"values", Array, []));
typed({~"mapValue", #{} = Map}) -> plain_fields(maps:get(~"fields", Map, #{}));
%% Timestamps, bytes, references, geographic points and non-finite numbers.
typed({Type, _}) when is_binary(Type) -> throw(unsupported).

%% Validation.

valid_project(Project) when is_binary(Project) ->
    re:run(Project, ~S"\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z", [{capture, none}]) =:= match;
valid_project(_) -> false.

valid_id(Id) ->
    valid_name(Id) andalso Id =/= ~"." andalso Id =/= ~".."
        andalso binary:match(Id, ~"/") =:= nomatch.

valid_name(Name) ->
    is_binary(Name) andalso byte_size(Name) > 0 andalso byte_size(Name) =< ?MAX_NAME
        andalso utf8(Name) andalso not reserved(Name).

reserved(<<"__", _/binary>> = Name) when byte_size(Name) >= 4 ->
    binary:part(Name, byte_size(Name), -2) =:= ~"__";
reserved(_) -> false.

utf8(Binary) -> unicode:characters_to_binary(Binary) =:= Binary.

%% Firestore writes update times as UTC RFC 3339 timestamps. Callers treat the
%% revision as opaque; check the shape before including it in a write.
valid_revision(Revision) when is_binary(Revision), byte_size(Revision) =< 40 ->
    re:run(Revision, ~S"\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,9})?Z\z", [{capture, none}]) =:= match;
valid_revision(_) -> false.
