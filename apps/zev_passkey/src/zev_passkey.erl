-module(zev_passkey).
-moduledoc """
Experimental passkey sign-in for applications that use `zev_session`: the
one-time challenge, the `<pass-key>` browser element, and checking the answer a
form posts. Accounts and stored passkeys stay in your application.

**Experimental.** The checks come from `zev_webauthn`, which is hand-written
and awaiting review. This API may change.

## Set up

Passkeys are bound to the site's host name, which is read from the session
origin. Browsers allow passkeys only on HTTPS or `http://localhost`, never on an
IP address, so for local work start with `APP_ORIGIN=http://localhost:4000` and
open that address. `available/1` tells a page whether passkeys can work.

Serve the element and load it in your layout:

```erlang
config() -> #{static => #{include => [fun zev_passkey:assets/0]}, ...}.
```

```html
<script type="module" src="/static/pass-key.js"></script>
```

## Create a passkey

Render a form inside `create/4` and keep the ceremony with the response:

```erlang
show(#{state := #{csrf := Csrf}} = Ctx) ->
    Ceremony = zev_passkey:start(NewUserId),
    Form = zev_passkey:create(Ceremony, Ctx, #{site => ~"Example", name => ~"New account"},
        zev_html:element(form, #{method => ~"post", action => ~"/passkeys"}, [
            zev_html:void(input, #{type => ~"hidden", name => ~"csrf", value => Csrf}),
            zev_html:void(input, #{type => ~"hidden", name => ~"credential"}),
            zev_html:void(input, #{name => ~"name", required => true}),
            zev_html:element(output, #{'data-pass-key-status' => ~""}, ~"Passkeys need JavaScript."),
            zev_html:element(button, #{}, ~"Create a passkey")])),
    zev_passkey:keep(Ceremony, page(Ctx, Form)).

create(#{state := #{form := #{~"credential" := Credential}}} = Ctx) ->
    case zev_passkey:register(Credential, Ctx) of
        {ok, #{id := Id, public_key := Key, sign_count := Count}, UserId} -> ...save, sign in...;
        {error, Reason} -> ...show the form again...
    end.
```

Store all three passkey values with the account. `id` is unique: refuse a
passkey whose ID is already stored.

## Sign in

Start with `start/0` and render a form inside `get/3` the same way. When it posts, look the passkey up
by `credential_id/1`, then check it:

```erlang
{ok, Id} = zev_passkey:credential_id(Credential),
Stored = ...find by Id...,
{ok, Count} = zev_passkey:authenticate(Credential, Stored, Ctx),
...store Count, then zev_session:renew/2 with the account...
```

## One answer per ceremony

A ceremony lasts ten minutes. Both verification functions consume it in
the handler process before checking the answer, even on failure. Render a
new form for another attempt. Use `start/0` for sign-in, `start/1` for
registration and `keep/2` for both. Renew the session after sign-in.

## The element

`<pass-key>` is headless: no styles, no shadow DOM, no markup of its own. On
submit it asks the browser for the passkey, writes the answer into
`input[name="credential"]` and lets the form post as usual, so sessions and form
protection stay on the server. See the comment at the top of `pass-key.js` for
its attributes, the optional `input[name="name"]` and `[data-pass-key-status]`
hooks, the `busy` attribute and the `pass-key-error` event. Passkeys cannot work
without JavaScript.
""".
-compile(warn_missing_doc).
-export([assets/0, available/1, start/0, start/1, keep/2, create/4, get/3, get/4,
         register/2, credential_id/1, authenticate/3]).
-export_type([ceremony/0, reason/0]).

-define(KEY, zev_passkey).
-define(GOOD_FOR, 600).

-doc "A challenge and the account ID a new passkey would belong to. Kept in the session.".
-opaque ceremony() :: #{challenge := binary(), user_id := binary() | undefined, purpose := register | authenticate, issued := integer()}.
-doc """
Why a posted answer was refused: `expired` (no ceremony in the session, or older
than ten minutes), `unavailable` (see `available/1`), or a `zev_webauthn:reason()`.
""".
-type reason() :: expired | unavailable | zev_webauthn:reason().

-doc """
The `<pass-key>` element for `static.include`: `#{~"pass-key.js" => Script}`.
Served under the static prefix, by default `/static/pass-key.js`. Load it with
`<script type="module">`.
""".
-spec assets() -> #{binary() => binary()}.
assets() ->
    {ok, Script} = file:read_file(filename:join(code:priv_dir(zev_passkey), "pass-key.js")),
    #{~"pass-key.js" => Script}.

-doc """
Whether passkeys can work at this site: the session origin is HTTPS, or is
`http://localhost`. An IP address never qualifies. Requires session middleware.
""".
-spec available(zev_http:context()) -> boolean().
available(Ctx) -> origin(Ctx) =/= unavailable.

-doc "A new sign-in ceremony for `get/3` or `get/4`.".
-spec start() -> ceremony().
start() -> ceremony(authenticate, undefined).

-doc """
A new registration ceremony. `UserId` is the account a created passkey will belong to: a
fresh ID on a sign-up page, the signed-in account's ID when adding a passkey.
It must be 1 to 64 bytes and hold no personal information; `register/2` hands
it back. Invalid IDs raise `{invalid_option, passkey, user_id, expected_1_to_64_bytes}`.
The ten-minute deadline uses wall time so it survives worker changes. A clock
step outside the allowed window requires a fresh ceremony.
""".
-spec start(binary()) -> ceremony().
start(UserId) when is_binary(UserId), byte_size(UserId) >= 1, byte_size(UserId) =< 64 ->
    ceremony(register, UserId);
start(_) -> invalid(user_id, expected_1_to_64_bytes).

invalid(Key, Reason) -> error({invalid_option, passkey, Key, Reason}, []).

ceremony(Purpose, UserId) ->
    #{purpose => Purpose, challenge => zev_webauthn:challenge(),
      user_id => UserId, issued => erlang:system_time(second)}.

-doc "Keeps the ceremony in the session with the response or render result that shows its forms.".
-spec keep(ceremony(), Result) -> Result when Result :: term().
keep(Ceremony, Result) -> zev_session:put(?KEY, Ceremony, Result).

-doc """
Wraps `Children` (a form) in `<pass-key mode="create">` carrying the creation
options. `Options` needs `site`, the name the passkey picker shows for your
application, and `name`, the account name it shows; a filled
`input[name="name"]` in the form replaces `name` in the browser. `exclude` lists
passkey IDs the account already has, so one device is not registered twice.
`attributes` adds attributes such as `id` or `class` to the element.
Invalid registration arguments raise `{invalid_option, passkey, Key, Reason}`.
WebAuthn validates the creation data before rendering the form. A restored
credential field is replaced on submit. The completed form goes through
`requestSubmit` with the original submitter and normal submit listeners.

Raises `{passkeys_unavailable, Origin}` when `available/1` is false.
""".
-spec create(ceremony(), zev_http:context(),
    #{site := binary(), name := binary(), exclude => [binary()], attributes => zev_html:attributes()},
    zev_html:children()) -> zev_html:tree().
create(#{purpose := register, challenge := Challenge, user_id := UserId}, Ctx, #{site := Site, name := Name} = Options, Children) ->
    element(~"create", zev_webauthn:creation_options(#{origin => usable(Ctx), challenge => Challenge,
        site => Site, user => #{id => UserId, name => Name}, exclude => maps:get(exclude, Options, [])}),
        maps:get(attributes, Options, #{}), Children);
create(#{purpose := register, challenge := _, user_id := _}, _, Options, _) when is_map(Options) ->
    case maps:is_key(site, Options) of
        true -> invalid(name, required);
        false -> invalid(site, required)
    end;
create(#{purpose := register, challenge := _, user_id := _}, _, _, _) -> invalid(options, expected_map);
create(_, _, _, _) -> invalid(ceremony, expected_registration).

-doc """
Wraps `Children` (a form) in `<pass-key mode="get">` carrying the sign-in
options: any passkey the person has for this site. `get/4` takes
`#{attributes => Map}` to add attributes such as `id` or `class`. Raises `{passkeys_unavailable, Origin}` when `available/1` is false.
""".
-spec get(ceremony(), zev_http:context(), zev_html:children()) -> zev_html:tree().
get(Ceremony, Ctx, Children) -> get(Ceremony, Ctx, #{}, Children).

-doc #{equiv => get(Ceremony, Ctx, #{}, Children)}.
-spec get(ceremony(), zev_http:context(), #{attributes => zev_html:attributes()}, zev_html:children()) ->
    zev_html:tree().
get(#{purpose := authenticate, challenge := Challenge}, Ctx, Options, Children) ->
    element(~"get", zev_webauthn:request_options(#{origin => usable(Ctx), challenge => Challenge}),
        maps:get(attributes, Options, #{}), Children).

-doc """
Checks a posted `credential` field against the session's ceremony. Returns the
passkey to store and the `UserId` given to `start/1`.
""".
-spec register(binary(), zev_http:context()) ->
    {ok, zev_webauthn:passkey(), UserId :: binary()} | {error, reason()}.
register(Credential, Ctx) ->
    maybe
        {ok, Expected, UserId} ?= expected(register, Ctx),
        {ok, Passkey} ?= zev_webauthn:register(Credential, Expected),
        {ok, Passkey, UserId}
    end.

-doc """
The passkey ID named in a posted sign-in `credential`, for finding the stored
passkey before `authenticate/3`. Proves nothing by itself.
""".
-spec credential_id(binary()) -> {ok, binary()} | {error, invalid}.
credential_id(Credential) -> zev_webauthn:credential_id(Credential).

-doc """
Checks a posted sign-in `credential` against the stored passkey and the
session's ceremony. Returns the signature counter to store.
""".
-spec authenticate(binary(), zev_webauthn:passkey(), zev_http:context()) ->
    {ok, non_neg_integer()} | {error, reason()}.
authenticate(Credential, Passkey, Ctx) ->
    maybe
        {ok, Expected, _} ?= expected(authenticate, Ctx),
        zev_webauthn:authenticate(Credential, Passkey, Expected)
    end.

element(Mode, Options, Attributes, Children) ->
    zev_html:element(~"pass-key",
        Attributes#{mode => Mode, options => iolist_to_binary(json:encode(Options))}, Children).

expected(Purpose, Ctx) ->
    case origin(Ctx) of
        unavailable -> {error, unavailable};
        Origin ->
            case zev_session:take(?KEY, Ctx) of
                {ok, #{purpose := Purpose, challenge := Challenge, user_id := UserId, issued := Issued}} ->
                    Age = erlang:system_time(second) - Issued,
                    case Age >= 0 andalso Age < ?GOOD_FOR of
                        true -> {ok, #{origin => Origin, challenge => Challenge}, UserId};
                        false -> {error, expired}
                    end;
                {error, unavailable} -> {error, unavailable};
                _ -> {error, expired}
            end
    end.

usable(Ctx) ->
    case origin(Ctx) of
        unavailable -> error({passkeys_unavailable, zev_session:origin(Ctx)});
        Origin -> Origin
    end.

origin(Ctx) ->
    Origin = zev_session:origin(Ctx),
    case uri_string:parse(Origin) of
        #{scheme := ~"https", host := Host} -> named(Host, Origin);
        #{scheme := ~"http", host := ~"localhost"} -> Origin;
        _ -> unavailable
    end.

named(Host, Origin) ->
    case inet:parse_address(binary_to_list(Host)) of
        {ok, _} -> unavailable;
        {error, _} -> Origin
    end.
