Build a résumé and an invitation in one Erlang module. Both pages share a layout, each has its own title, and an unknown address leads back home.

Use Erlang/OTP 28 or newer and a matching Ze’ev CLI. See [Installation](/docs/installation) for prerequisites.

## Start small {#create}

From the folder where you keep projects, create the app with the CLI.

@snippet small_site_new "Terminal · projects folder" terminal

The second command takes you into `homepage/`. Run `bin/zev server --no-shell` there. Keep using this folder for the rest of the guide.

Open [the home page](http://127.0.0.1:8080/) to see the welcome message. Visit [a missing address](http://127.0.0.1:8080/missing) to see the generated 404 page. Stop the server with Ctrl-C while replacing the example files.

## Add your pages {#pages}

In `homepage/`, create the work history file. Files directly under `priv/` travel with the app. Only files in public asset directories get their own URLs.

@snippet small_site_jobs "priv/work-history.json"

Replace the home template. The section between the two jobs tags repeats once per entry. The browser displays the ampersand in the job title as ordinary text.

@snippet small_site_home "priv/views/home.mustache"

Create a second template for the invitation.

@snippet small_site_rsvp "priv/views/rsvp.mustache"

Create the folder `priv/public/` and a file `styles.css` inside it containing `body { color: navy; }`. Ze'ev serves this file at `/styles.css`. Replace the shared layout below to apply the color to both pages. The optional font link appears when you set `FONTS_URL` to a stylesheet URL before starting the server.

@snippet small_site_layout "priv/views/layouts/site.mustache"

## Connect the addresses {#routes}

Replace the application module. Each `zev:get` names an address and a template. The optional third argument supplies the values that the template reads under `data`.

@snippet small_site_app "src/homepage.erl"

The first argument to `zev:json_file` names the OTP application that owns the file. Ze'ev reads the file when it builds the routes. Requests reuse that data. The 404 setting renders `priv/views/404.mustache` with the same layout and keeps the HTTP status.

Run `bin/zev test`. The generated test checks that the home page returns 200 and a missing page returns 404, both with a `<main>` element. Once it passes, run `bin/zev server --no-shell`. Open [the résumé](http://127.0.0.1:8080/) and follow **Join us** to [the invitation](http://127.0.0.1:8080/rsvp). Follow **Back to work history**. In `priv/work-history.json`, change “Build tools.” and save. The development server restarts the app and shows your updated text. Changing a template or stylesheet refreshes the page without restarting the app.

## Add a page with one line {#another}

Leave the server running. Create `priv/views/about.mustache` containing `<h1>About</h1>`. Add `zev:get(~"/about", ~"about"),` immediately after the opening `[` in `routes/0` in `src/homepage.erl`. Visit [About](http://127.0.0.1:8080/about).

For a greeting that changes with the address, create `priv/views/hello.mustache` containing `<h1>Hello, {{params.name}}</h1>`. Add `zev:get(~"/hello/:name", ~"hello"),` just below the About route. Open [the greeting](http://127.0.0.1:8080/hello/Ada) to see “Hello, Ada”. The `:name` in the route makes the value available as `params.name`.

To personalize the browser tab too, replace the greeting route with this entry. Keep the template as it is.

@snippet small_site_greeting "src/homepage.erl · route entry"

The function runs once per matching request. It receives the same [context](/docs/routing#context) as any other handler. Visit [Ada’s page](http://127.0.0.1:8080/hello/Ada) and the tab title now reads “Welcome, Ada”.

Stop the server with Ctrl-C and run `bin/zev test` again. See [Pages](/docs/views) for validation and custom responses or [Package a release](/docs/releases) to run the site on its own.
