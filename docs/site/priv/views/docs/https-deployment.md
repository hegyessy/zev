You will serve the forms app over [HTTPS](/docs/glossary#https), keep its HTTP listener private, and verify [sessions](/docs/glossary#session) and [cookies](/docs/glossary#cookie) in a browser. A **reverse proxy** handles encrypted browser connections and forwards requests to Ze'ev.

<figure class="journey"><figcaption>Request path</figcaption><div class="request-flow">
  <span>Browser</span><b>→</b><strong>HTTPS</strong><b>→</b>
  <span>Proxy</span><b>→</b><strong>private HTTP</strong><b>→</b>
  <span>Ze’ev on 127.0.0.1:4000</span>
</div></figure>

<h2 id="1-keep-the-apps-listener-private">1. Keep the app's listener private</h2>

For Live, limit simultaneous streams per client address at your trusted proxy, for example to 16 per address. Count across cookies and use the address observed at the trusted edge. Allow for shared networks. Live reserves one eighth of the node limit (rounded down) for requests where your authentication middleware assigns a verified integer or nonempty binary `user_id` in `state`. Never copy that value from client input. Keep checking access in each component. See [Live limits](/docs/live-member-editor#limits).

Rate-limit requests that start new sessions at the proxy. For example, begin with ten new form or token requests per minute per client address and tune for shared networks. Budget total new sessions over the idle lifetime below the store capacity. The memory store defaults to 10,000 sessions and 30 minutes idle. When full it refuses new sessions with 503.

The session [origin](/docs/glossary#origin) must match the browser’s public HTTPS address, without a path or trailing slash. Ze'ev does not derive it from `Host` or forwarded headers.

`127.0.0.1` allows a proxy on the same machine to reach the app. Keep port 4000 closed to public connections. A proxy elsewhere needs a private network connection restricted to that proxy.

For container packaging, follow [Docker and containers](/docs/docker). A listener inside a container needs its container interface address; restrict access using the published host address or a private container network.

### Fieldnotes tutorial

Keep `origin => development` in `src/fieldnotes.erl` so the release reads `APP_ORIGIN`. Follow [chapter 8](/docs/fieldnotes-release#configure) with the same absolute `ZEV_DATABASE` path for setup and startup. Choose a file outside the release and keep `data/development.sqlite3` for development.

In the [startup commands](/docs/fieldnotes-release#start), replace the loopback value of `APP_ORIGIN` with your public HTTPS address, for example `https://app.example.com`. Once the release is running, [continue to the proxy setup](#2-configure-the-public-entrance).

### Standalone forms app

In the [Forms](/docs/forms) example, set these values in `config/0` in `src/fieldnotes.erl`. Keep all Ze'ev dependencies on the same version. See [Shared layouts](/docs/layouts#add).

@snippet https_deployment_01 "src/fieldnotes.erl · minimal config/0"

Replace `app.example.com` with your hostname, retain other app settings, and keep `[zev:browser()]` on the form’s GET and POST routes. Remove `development_http => true`.

@snippet https_deployment_02 "Terminal · fieldnotes folder, development server stopped" terminal

Expect passing tests and a running release. Use [release control](/docs/releases#start-identify-and-stop) to stop it. Session configuration changes require a restart.

<h2 id="2-configure-the-public-entrance">2. Configure the public entrance</h2>

Choose a host or proxy that supplies HTTPS. For Caddy on the same machine, use:

@snippet https_deployment_03 "Caddyfile"

Point the hostname’s DNS record at your server and allow Caddy to receive public HTTP/HTTPS traffic. Follow its [certificate requirements](https://caddyserver.com/docs/automatic-https) and [proxy header rules](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy#headers). Open your public address; it should serve the app over HTTPS.

<h2 id="3-try-a-real-browser-visit">3. Try a real browser visit</h2>

Open `https://app.example.com/preferences`, save a display name, then open a second tab. Expect the same name and an HTTPS address. In browser developer tools, inspect the session cookie:

<div class="table-scroll" tabindex="0" role="region" aria-label="Session cookie settings"><table><thead><tr><th scope="col">Setting</th><th scope="col">Expected value</th></tr></thead><tbody><tr><td>Name</td><td><code>__Host-zev_fieldnotes</code></td></tr><tr><td>Secure / HttpOnly</td><td>Enabled: HTTPS only; browser JavaScript cannot read it.</td></tr><tr><td>Path / Domain</td><td><code>/</code> / no server-set Domain</td></tr><tr><td>SameSite</td><td>Lax: restricts sending cookies from other sites.</td></tr></tbody></table></div>

The cookie holds an identifier; session values stay on the server. Preserve `Cache-Control: no-store` on session and token responses and exclude session pages from proxy caching. The memory store used here clears on restart. Cookie settings do not provide login or permissions.

<h2 id="4-keep-browser-api-origins-explicit">4. Keep browser API origins explicit</h2>

Pages and APIs at one origin need no [CORS](/docs/glossary#cors) configuration. For a separate frontend, follow [browser API setup](/docs/sessions#cross-origin): allow its exact origin in CORS and [CSRF](/docs/glossary#csrf) settings, enable request credentials, and send the CSRF token on writes. Credentialed requests cannot use a wildcard origin.

Sibling subdomains have different origins; Ze'ev still checks the exact origin for writes. A frontend on another site may need `same_site => none` and HTTPS. Browser privacy rules may still block cookies; test your supported browsers.

<details class="explainer"><summary>A request is rejected</summary><ul><li><strong>403:</strong> Check the origin, cookie, and CSRF token; refresh stale forms.</li><li><strong>409:</strong> The session changed or expired; refresh before retrying.</li><li><strong>413:</strong> Send less data.</li><li><strong>503:</strong> Investigate the unavailable session store.</li><li><strong>Browser network/CORS error:</strong> Check whether the server received the write before retrying.</li></ul></details>

## What has been checked {#what-has-been-checked}

These settings are tested behind a local HTTPS proxy. Verify your public proxy and certificates separately.
