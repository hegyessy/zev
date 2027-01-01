Signing in means your app checks who someone is, then remembers that in their session. Ze'ev provides the session, the browser protection and the record storage. Your app owns the accounts and the rules about who may see what.

## Add it {#add}

These excerpts come from [Private todos](/docs/private-todos), an app with [sessions](/docs/sessions) and a database of local accounts. On private routes, run `zev:browser()` first, then `tasknotes_auth:require/2`. It redirects visitors to login if the session has no account.

@snippet private_resource_auth "src/tasknotes_auth.erl"

`tasknotes_auth:verify/2` borrows a connection to look up the account. It returns the connection before `tasknotes_accounts:verify/2` checks the password. The [account modules](/docs/private-todos#setup) use PBKDF2 from Erlang's `crypto` application to hash passwords.

## Use it {#use}

Protect both login routes with `zev:browser()`. GET shows the form and POST checks the submission. Only a verified account reaches `zev_session:renew/2`, which replaces the session's data and gives the browser a new identifier and token.

@snippet login_post "src/tasknotes_login_page.erl · post/1"

A wrong username and a wrong password produce the same message. A protected POST to `/logout` clears the session and redirects.

@snippet private_resource_logout "src/tasknotes_logout.erl"

Put the sign-in check in front of every private route with a [group](/docs/middleware#use), and leave the home and login routes outside it. Inside a private page, the account is `user_id` in `state`. Set the owner of a new record from the session. Return 404 for someone else's record, including on update and delete requests.

### Sign in with a passkey {#passkeys}

A passkey lets a visitor sign in with their device. The device verifies the person, for example with a fingerprint or PIN, and signs a challenge. Your app checks the signature with the saved public key. The experimental `zev_passkey` library adds this to an app with sessions. It keeps a one-time challenge in the session, serves the `<pass-key>` browser element, and checks the answer a form posts. Your app still owns accounts and stores each passkey.

**Experimental.** The hand-written checks in `zev_webauthn` are awaiting review by someone with WebAuthn experience. Read that module before relying on it for anything valuable.

[Install `zev_passkey`](/docs/libraries#install) and use a hostname for the session origin. `zev_passkey:available(Ctx)` requires HTTPS or `http://localhost` and rejects IP addresses. With `origin => development`, run `APP_ORIGIN=http://localhost:4000 bin/zev server --port 4000` from your app folder. If you set a fixed origin, change it to `http://localhost:4000` too. Open that exact address.

Serve the element with your other static files and load it in the layout.

<div class="code-block"><div class="code-label">Inside config/0</div><pre tabindex="0"><code>static =&gt; #{include =&gt; [fun zev_passkey:assets/0]}</code></pre></div>

<div class="code-block"><div class="code-label">priv/views/layouts/site.mustache</div><pre tabindex="0"><code>&lt;script type="module" src="/static/pass-key.js"&gt;&lt;/script&gt;</code></pre></div>

A **ceremony** pairs one challenge with its answer. Wrap the sign-up form in the element and keep the ceremony with the response. The element fills in the hidden `credential` field before submitting. In this example `new_account_id/0` is your own function. Return a fresh binary of 1–64 bytes without personal information.

<div class="code-block"><div class="code-label">A sign-up page</div><pre tabindex="0"><code>-include_lib("zev_html/include/zev_html.hrl").

show(#{state := #{csrf := Csrf}} = Ctx) -&gt;
    Ceremony = zev_passkey:start(new_account_id()),
    Form = zev_passkey:create(Ceremony, Ctx, #{site =&gt; ~"Tasknotes", name =&gt; ~"New account"},
        ?Form(#{method =&gt; ~"post", action =&gt; ~"/passkeys"}, [
            ?Input(#{type =&gt; ~"hidden", name =&gt; ~"csrf", value =&gt; Csrf}),
            ?Input(#{type =&gt; ~"hidden", name =&gt; ~"credential"}),
            ?Label([~"Account name", ?Input(#{name =&gt; ~"name", required =&gt; true})]),
            ?P(#{'data-pass-key-status' =&gt; ~"", role =&gt; ~"status"}, ~"Passkeys need JavaScript."),
            ?Button(~"Create a passkey")])),
    zev_passkey:keep(Ceremony, zev:html(Ctx, Form)).</code></pre></div>

Put GET and POST behind `zev:browser()`. The POST handler checks the answer. On success, store the passkey with the account ID you gave `start/1`. The `accounts` functions here belong to your app.

<div class="code-block"><div class="code-label">Receiving a new passkey</div><pre tabindex="0"><code>create(#{state := #{form := #{~"credential" := Credential}}} = Ctx) -&gt;
    case zev_passkey:register(Credential, Ctx) of
        {ok, #{id := Id, public_key := Key, sign_count := Count}, UserId} -&gt;
            ok = accounts:add_passkey(UserId, Id, Key, Count),
            zev_session:renew(#{user_id =&gt; UserId}, zev_http:redirect(~"/"));
        {error, _Reason} -&gt;
            zev_http:redirect(~"/welcome")
    end.</code></pre></div>

To sign in, create a ceremony with `zev_passkey:start()`, wrap the form in `zev_passkey:get/3` and save the ceremony with `zev_passkey:keep/2`. Reserve `start/1` for registration. Look up the passkey named in the posted answer, check it and store the new counter.

<div class="code-block"><div class="code-label">Signing in</div><pre tabindex="0"><code>sign_in(#{state := #{form := #{~"credential" := Credential}}} = Ctx) -&gt;
    maybe
        {ok, Id} ?= zev_passkey:credential_id(Credential),
        {ok, #{user_id := UserId} = Stored} ?= accounts:find_passkey(Id),
        {ok, Count} ?= zev_passkey:authenticate(Credential, Stored, Ctx),
        ok = accounts:used(Id, Count),
        zev_session:renew(#{user_id =&gt; UserId}, zev_http:redirect(~"/"))
    else
        _ -&gt; zev_http:redirect(~"/welcome")
    end.</code></pre></div>

A ceremony lasts ten minutes. Each verification attempt consumes the challenge before checking the answer. Show a fresh form after a failure. Renew the session on success. Refuse a new passkey whose `id` is already stored. In tests, `zev_webauthn_test` simulates a device and can supply both valid and invalid answers.

Passkeys need JavaScript. Offer a recovery process if someone who loses every passkey should be able to regain access. Changing the site's host name orphans every passkey made under the old one. User verification is always required, and the make of device is not checked.

## Limits {#limits}

The local tutorial creates accounts from an operator shell. Your app owns registration and recovery. Before public use, serve sign-in over [HTTPS](/docs/https-deployment) and limit repeated login attempts.

Memory sessions sign everyone out on restart. [Durable sessions](/docs/durable-sessions) preserve unexpired sign-ins. Fetch a fresh form token after login or logout. The sign-in check above reads the session without checking the account again. If you disable an account, also end its sessions.

## Go further {#next}

- [Private todos with sign-in](/docs/private-todos) walks through accounts, passwords, ownership checks, tests and a packaged release.
- [Private todos with Supabase](/docs/supabase) uses hosted accounts instead.
- [Private todos in PostgreSQL](/docs/postgresql-app) keeps the same sign-in with a SQL database.
- [Sessions](/docs/sessions) explains cookies, expiry and what the browser can see.
