Let browser JavaScript read and change the same display name as your ordinary preferences form. Continue in the same `fieldnotes/` app after [Saved members and books](/docs/fieldnotes-records), with the server stopped.

## Add a small JSON API {#api}

Create the API module in `src/`.

@snippet sessions_api "src/fieldnotes_api.erl"

GET `/api/session` returns the current name and CSRF token. POST `/api/preferences` validates the submitted JSON and saves the name under the same `display_name` key as the form. POST `/api/reset` clears the entire session. The handler returns the response from `zev_session:put/3` or `clear/1` so the session middleware can apply the change.

Replace `src/fieldnotes.erl` to register all three routes.

@snippet fieldnotes_sessions_app "src/fieldnotes.erl"

It keeps the live greeting, preferences form, shared frame, member and book routes and database setup. The API uses `zev:browser(#{errors => json})` so middleware failures are JSON too.

Create the API test in `test/`.

@snippet sessions_tests "test/fieldnotes_api_tests.erl"

Run `bin/zev test`. Expect the greeting, team, ordinary form, generated resources and new API tests to pass together.

## Use it from the browser {#client}

Start `bin/zev server --port 4000` and open [preferences](http://127.0.0.1:4000/preferences). Open your browser's developer tools. Run the following code in the JavaScript console for that tab.

@snippet sessions_fetch "Browser console · http://127.0.0.1:4000"

Expect `{name: 'Ada'}`. Reload the preferences page. Its input also contains `Ada`. The session stores values on the server. The browser carries a random identifier in a cookie. `credentials: 'include'` sends that cookie, and the script returns the CSRF token in a header.

The script checks each response before continuing. A failed or uncertain write needs inspection of the current state before another attempt. Obtain a fresh token after resetting the session, signing in or signing out.

## Know what is remembered {#limits}

The default memory session expires after 30 minutes idle or eight hours total. This tutorial's memory store also loses every session when the app stops. [Durable sessions](/docs/durable-sessions) keeps unexpired sessions across restarts on one node.

Keep the session response's `Cache-Control: no-store` header through any proxy. If the request fails, check the status in the console.

- **403** means the session, origin or token was rejected. Reload the page at the exact address above to get a fresh form.
- **409** means another request changed the session before this save finished. Review the current value before resubmitting. See [overlapping requests](/docs/sessions#overlaps).
- **503** means storage is unavailable. The write may have happened, so read the current state before retrying.

A session lets the app recognize a returning browser. Anyone using that browser profile can change the name. The display name grants no permission over the public member and book records.

## Check browser separation {#check}

In the first browser, save `Ada` through the form. Open [preferences](http://127.0.0.1:4000/preferences) in a new private window. Expect an empty name. Save `Sam` there. Reload the original window and check that it still shows `Ada`.

Stop with `q().` and restart with `bin/zev server --port 4000`. Reload both windows. Both name fields should be empty, while the saved members and books remain. The live greeting remains page-local too.

Stop the server and continue with [Styles and page behavior](/docs/fieldnotes-assets). [Sessions](/docs/sessions) covers cookies, cross-origin clients and expiry; [Sign in](/docs/auth) adds verified accounts and ownership checks.
