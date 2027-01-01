A session lets your app remember a browser between requests. Here a form and a JSON API share a display name. The values stay on the server. The browser holds only a random identifier in a cookie.

## Add it {#add}

Start with the preferences page from [Forms](/docs/forms#add). It already has sessions set up. In another generated app, run `bin/zev add sessions --dry-run` from the app folder, then `bin/zev add sessions` and `bin/zev build`.

The session [origin](/docs/glossary#origin) must match the scheme, host and port you open in the browser. A browser leaves out the usual port of a scheme, so `https://app.example.com:443` is the same origin as `https://app.example.com`. Setup generates `origin => development`, which follows the local server's printed address unless you set `APP_ORIGIN`. A packaged app needs an explicit origin. See [configuration](/docs/configuration#sessions).

With the server stopped, add the API routes. This short module keeps the form's explicit origin of `http://127.0.0.1:4000`. If you're following the Fieldnotes tutorial, use [the full application module](/docs/fieldnotes-sessions#api) to preserve your other routes.

@snippet sessions_app "src/fieldnotes.erl"

`zev:browser()` loads the session and checks the origin and CSRF token on writes. For JSON routes, `zev:browser(#{errors => json})` also reports failures as JSON.

## Use it {#use}

Read a value with `zev_session:get/3`. To change it, wrap your response in `zev_session:put/3` and return that response from the handler. The middleware saves the change after rendering, before sending the response. An exception discards it. `zev_session:clear/1` retires the session and removes its data.

Create the API module. It parses JSON, checks the submitted name and remembers it.

@snippet sessions_api "src/fieldnotes_api.erl"

From `fieldnotes/`, run `bin/zev server --port 4000` and open [preferences](http://127.0.0.1:4000/preferences). Run this script in the browser console. It fetches a CSRF token from `/api/session` and sends it back in a header. The browser attaches the cookie.

@snippet sessions_fetch "Browser console · your app's origin"

Expect `{name: 'Ada'}`, and the same name in the form on the next page load.

### A frontend on another origin {#cross-origin}

For a frontend on another origin, add `zev_cors` to dependencies and runtime applications. Allow the frontend's exact origin in both [CORS](/docs/glossary#cors) and CSRF settings. Use absolute API URLs such as `https://api.example.com/api/session` in both `fetch` calls and keep `credentials: 'include'`.

@snippet sessions_cors_dependency "rebar.config · add inside deps"

@snippet sessions_cors_config "src/fieldnotes.erl · config/0 for a hosted API"

Cookies shared across sites need `same_site => none` and HTTPS, and browser privacy settings can still refuse them.

On a first visit, return the literal CSRF token in the GET body or a GET or HEAD response header. This saves the new session even on a validation error. A HEAD body is never sent. To start a session without displaying a token, including for a new event stream or a custom encoded token, wrap the response in `zev_session:ensure/1`. Session writes already save it on ordinary responses.

Every stream under `zev:browser()` requires a session, even with the default stream authorizer. Call `zev_session:ensure/1` to start one on a first visit. Streams cannot write session data. Serve public streams that need no session outside this middleware.

### Share sessions with Redis or Valkey {#redis}

When requests can reach different app servers, give each server its own connection to the same Redis 7 or Valkey 8 primary. The primary checks expiry and versions and switches identifiers during login. Each server can then read the same preferences.

Try it locally with OTP 28 and a Ze'ev checkout containing `apps/zev_session_redis`. To test the adapter in isolation, install `redis-server` or `valkey-server`. From the checkout root run `scripts/test_session_redis redis-server` or `scripts/test_session_redis valkey-server`. Expect EUnit to pass. The script starts and removes its own server on a private Unix socket.

For the preferences app above, start a dedicated local server on loopback port 6379 with eviction disabled. From `fieldnotes/`, create `_checkouts/` and copy the checkout's `apps/zev_session_redis` directory into it. Add the atom `zev_session_redis` to `deps` in `rebar.config` and to `applications` in `src/fieldnotes.app.src`. This local override is for testing and cannot be locked for distribution.

In `src/fieldnotes.erl`, export `children/0`, add the worker below and replace `config/0`. Keep the routes. Ze'ev supervises the named connection, which the store uses for each request.

@snippet sessions_redis "src/fieldnotes.erl · worker and settings"

Start `bin/zev server --port 4000`, save a display name and restart just the app. Reload preferences in the same browser. The name should remain. Switching from memory starts fresh sessions.

Use the same prefix and limits on all app servers. Reserve a different prefix per environment. Only trusted applications should write to the store. For remote connections, configure authenticated, verified TLS on [eredis](https://hexdocs.pm/eredis/eredis.html). Keep session data, credentials and server logs private.

Expiry uses the primary's clock. A successful write can be lost during failover or when restoring old data, including a sign-out. Change to a fresh prefix on every app server before resuming traffic in that case. See `h(zev_session_redis).` in an Erlang shell for required commands and limits.

## Limits {#limits}

By default, a session expires after 30 minutes idle or 8 hours in total. An expired identifier loads an empty session. The memory store loses its sessions on restart. [Durable sessions](/docs/durable-sessions) preserve unexpired sessions on disk.

`development_http => true` permits plain HTTP on loopback only. Cookies do not distinguish ports, so apps sharing a host need different session namespaces.

Production defaults use a Secure, HttpOnly, SameSite=Lax cookie with a `__Host-` prefix; see [HTTPS](/docs/https-deployment). Session responses carry `Cache-Control: no-store`; preserve it through proxies.

| Failure | What to do |
| --- | --- |
| 403: missing or rejected session, origin or token | Load a fresh page or bootstrap the API again; obtain a new token after login or logout. |
| 409: the session changed while this request was running | See [overlapping requests](/docs/sessions#overlaps). Show the current state and let the visitor choose what to resubmit. |
| 503: the store is unavailable | Check the saved state before retrying; a write may already have happened. |

### Overlapping requests {#overlaps}

A page can send several requests at once, and a visitor can have two tabs open. Each request works with the session as it was when the request arrived. If the session changes before the request finishes, the result depends on what the request did and what changed.

| This request | Meanwhile | Result |
| --- | --- | --- |
| Only reads values | Another request saves a value | This request's own response. |
| Saves a value, or renews the session | Another request saves a value | 409. The other request's value is kept. |
| Reads or saves | Another request clears or renews the session, as sign-out and sign-in do | 409. |
| Reads or saves | The session expires | 409. |
| Clears the session, as sign-out does | Another request clears or renews it, or it expires | 409. The response leaves the cookie alone because another tab may have signed in. Check the current session before offering sign-out again. |
| Opens an event stream | Another request saves a value | 409. A stream stays open only while the session it read is unchanged. |

A logout that loads an already retired ID clears the stale cookie and succeeds. It cannot revoke a different session created by a renewal. Responses can arrive out of order and remove a newer cookie, so wait for sign-in to finish before starting sign-out.

Two requests that only read never conflict. Reading means `zev_session:get/3`, `zev_session:token/1` or `zev_session:ensure/1`. Saving means `zev_session:put/3` or `zev_session:delete/2`.

A 409 replaces the handler's response with `Your session changed in another request. Reload the page before trying again.`, or `{"error":"session_conflict"}` with `errors => json`. The handler has already run, and Ze'ev does not run it again. Anything it saved outside the session, such as a database row, stays saved.

After a 409, load the current state and let the visitor decide whether to submit again. Do not resend the request automatically. After a sign-in or sign-out, fetch a new CSRF token first. To avoid conflicts from your own page, send requests that save session values one after another. Requests that only read can run alongside them.

A session recognizes the browser. To identify the person and decide what they may change, see [Sign in](/docs/auth).

<details class="explainer"><summary>Use the libraries without the zev bundle</summary><p>Supervise your own store, then apply session middleware before CSRF:</p>
<div class="code-block"><div class="code-label">Application code</div><pre tabindex="0"><code>{{data.snippets.sessions_independent}}</code></pre></div>
<p><code>zev:compile/1,2</code> starts no workers, so tests need temporary stores. Custom stores implement <code>zev_session_store</code>; see its <a href="https://github.com/hegyessy/zev/blob/main/apps/zev_session/include/zev_session_store_contract.hrl">contract tests</a>.</p></details>

## Go further {#next}

- [Fieldnotes: remember a visitor](/docs/fieldnotes-sessions) uses the same session from a form and a browser API.
- [Durable sessions](/docs/durable-sessions) survive a restart on one Erlang node.
- [Sign in](/docs/auth) turns a verified account into a session.
- [Forms](/docs/forms) is the usual way a session gets its first value.
- [Configuration](/docs/configuration#sessions) lists the expiry and cookie settings.
- In an Erlang shell, `h(zev_session).` has every helper and its guarantees.
