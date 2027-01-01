Middleware is a function that runs around your handlers: before, to prepare the request or turn it away; after, to adjust the response. Write it once and every route it covers gets it.

## Add it {#add}

Start in `fieldnotes/` from [Your first app](/docs/getting-started) with the server stopped. Create `src/fieldnotes_middleware.erl`. The function takes the request context and `Next`, which runs the rest of the request. It labels the visitor before calling `Next` and sets a cache header on the response.

@snippet middleware "src/fieldnotes_middleware.erl"

`zev_http:assign/3` returns a new context with the visitor under `state`. Pass that context to `Next` so the handler can read the value. In `src/fieldnotes.erl`, add the `middleware` entry below to the map returned by `config/0`. Keep your existing IP and view settings.

@snippet middleware_config "src/fieldnotes.erl · config/0"

## Use it {#use}

Add the following line to `priv/views/home.mustache`. Run `bin/zev server --port 4000` from `fieldnotes/` and open [the home page](http://127.0.0.1:4000/). Expect “Welcome, reader.” In a second terminal, run `curl -i http://127.0.0.1:4000/` and look for `cache-control: no-store` above the HTML.

```html
<p>Welcome, {{state.visitor}}.</p>
```

For a check that applies to selected routes, put a list of middleware functions between the path and the handler. Those functions run after matching, so they can read path parameters.

The [private todos app](/docs/private-todos) uses `zev_web:group/2` to apply a sign-in check to several routes. The function returns ordinary route declarations. The following example uses that app’s own authentication and database modules.

@snippet grouped_routes "src/tasknotes.erl · routes/0"

Here browser protection and the sign-in check run first, then the store is opened only for the todo routes. Public routes stay outside the group. Nested groups run the outer checks first.

## Limits {#limits}

Middleware runs in list order and sees responses in reverse: A, B, handler, B, A. App-wide middleware wraps the router, so it also sees 404 and 405 answers; route middleware runs only after a match. Call `Next` at most once. A step that returns a response without calling `Next` stops everything after it, and the steps before it still receive that response. Groups add no path prefix and no generated routes.

Use `state` for values shared during one request and `data` for what a page prepares for its template; a key of your own named `state` in page data becomes `data.state`. `state` accepts any Erlang value, including ones a template cannot show, such as a database handle or a map keyed by ID. A template reads only the entries its tags name; see [template limits](/docs/templates#limits). Nothing in the context survives into the next request; that is what [sessions](/docs/sessions) and [records](/docs/records) are for. A label like "reader" says nothing about who the visitor is or what they may do.

## Go further {#next}

- [Fieldnotes: pages and shared HTML](/docs/fieldnotes-pages) prepares shared site information for every page.
- [Sessions](/docs/sessions) shows `zev:browser()`, the middleware that loads a session and checks a form's origin.
- [Sign in](/docs/auth) builds a sign-in check with this pattern.
- [Routing](/docs/routing) explains how a request is matched before route middleware runs.
- In an Erlang shell, `h(zev_http).` describes the context and the helpers that change it.
