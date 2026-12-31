Build a Linux image of your generated app, open it on your laptop, and stop it cleanly. The image contains an OTP release, so its host needs a container runtime rather than Erlang or Ze’ev.

The standard starter includes a `Dockerfile`, `.dockerignore`, and explicit `BIND_IP` setting. The [minimal starter](/docs/small-sites) skips these.

## 1. Prepare the app {#prepare}

Start with `fieldnotes` from [Your first app](/docs/getting-started), generated with the current CLI. With OTP 28, rebar3, and Git available, run `zev new fieldnotes` from your projects directory. Then enter `fieldnotes/`. Run the commands below from `fieldnotes/`. Run `bin/zev test` to resolve dependencies and create `rebar.lock`; expect a successful test run. Commit the lockfile alongside your source. Read [Package a release](/docs/releases) for the release’s lifecycle and stable node identity.

If you have replaced the generated `config/0` callback while following another guide, preserve its bind-address setting: read `{ok, Ip} = inet:parse_address(os:getenv("BIND_IP", "127.0.0.1"))` and include `ip => Ip` in the returned map alongside your other settings. The container image sets `BIND_IP=0.0.0.0` so published ports can reach the app.

Install a Docker-compatible runtime with BuildKit support. The generated Dockerfile uses an OTP 28 builder and a matching Debian runtime, builds with `bin/zev release`, and copies only the packaged release to the final image. The app runs as user `app`, UID and GID 1000. The build stage contains the compiler and Git; the runtime stage contains the release and its operating-system libraries.

The build downloads Ze’ev’s packages from its registry.

<details class="explainer"><summary>If your app has its own private Git dependencies</summary><p>In the Dockerfile, change <code>RUN bin/zev release</code> to <code>RUN --mount=type=ssh --mount=type=secret,id=known_hosts,target=/root/.ssh/known_hosts bin/zev release</code>. Load your SSH key into the host’s SSH agent and check that <code>~/.ssh/known_hosts</code> holds a verified key for your Git host. Then add <code>--ssh default --secret id=known_hosts,src="$HOME/.ssh/known_hosts"</code> to the build command below. The build uses both only while fetching dependencies and does not copy your private key into an image.</p></details>

The `.dockerignore` excludes build outputs, Git history, local environment settings, secret folders, common key files, and local data. Review the build context when adding your own credential files: an ignore list cannot recognize every secret name. Never pass a private key or token as a Docker build argument or bake it into the Dockerfile.

## 2. Build for Linux {#build}

@snippet docker_build "Terminal · fieldnotes folder · Docker" terminal

Expect a successful release build and an image tagged `fieldnotes:local`. The first build downloads base images and dependencies.

The release command runs the app’s configured asset build. Tailwind apps use their pinned Linux tool. If your own build hook requires Deno or another tool, install it in the Dockerfile’s build stage before the release step; the runtime image needs only the resulting assets.

The build targets the runtime’s default Linux architecture. Build on the target architecture, or select its platform explicitly using your runtime’s platform option. A macOS release cannot be copied into a Linux image. An ARM64 build does not establish AMD64 support; run the finished image on each target you intend to use.

On Apple Silicon, an AMD64 image runs through instruction translation. OTP can fail during startup in that environment before your app loads. Use native AMD64 Linux hardware to verify an AMD64 deployment with ordinary VM settings. The [contributor verification guide](https://github.com/hegyessy/zev/blob/main/docs/contributing/linux-verification.md#experimental-amd64-translation) describes a source-only diagnostic experiment; its results do not establish native AMD64 coverage.

<details class="explainer"><summary>Apple containers on macOS</summary><p>Apple’s <code>container</code> tool builds standard container images (the OCI image format) on Apple Silicon. With its system and builder running, use these commands from the same app folder:</p><div class="code-block terminal"><pre tabindex="0"><code>{{data.snippets.docker_apple_build}}</code></pre></div><div class="code-block terminal"><pre tabindex="0"><code>{{data.snippets.docker_apple_run}}</code></pre></div><p>Use <code>container logs fieldnotes</code>, <code>container exec fieldnotes /app/bin/fieldnotes rpc erlang node</code>, and <code>container stop fieldnotes</code> for inspection and shutdown. Runtime versions and architecture-specific verification are recorded in the contributor evidence, rather than inferred from OCI compatibility.</p></details>

## 3. Run and check the app {#run}

@snippet docker_run "Terminal · Docker" terminal

Open **http://127.0.0.1:4000/**; expect the welcome page. `PORT` chooses the app’s listener port. The generated app explicitly reads `BIND_IP`; its normal default is `127.0.0.1`, while the Dockerfile sets `0.0.0.0` so traffic can enter the container. This is application configuration, not a new framework-wide environment setting. The published host port above remains restricted to your laptop’s loopback interface.

@snippet docker_control "Terminal · Docker" terminal

Expect startup and request logs on standard output, an HTTP 200 response, the node `fieldnotes@localhost`, and its operating-system process ID. `docker stop` sends SIGTERM and allows 30 seconds for shutdown before forcing termination. Check your runtime’s logs and exit status when diagnosing a failure. Remove the stopped container with `docker rm fieldnotes` before reusing its name.

Keep the generated localhost node name stable. Each container creates its own random [cookie](/docs/releases#stable-local-identity) in `/home/app`, so that folder must stay writable. Erlang release control belongs inside the same container; do not publish its distribution ports. For explicit release shutdown after checking its identity, run `docker exec fieldnotes /app/bin/fieldnotes stop`. Container hostnames may change without changing this local node identity.

## 4. Keep configuration, secrets, and data outside the image {#data}

A generated resource uses SQLite. Mount a persistent directory at `/app/data`, writable by UID/GID 1000. Give [offline database commands](/docs/database-operations) and the running release the same filename.

@snippet docker_runtime_config "Container environment"

Keep backups outside the image. Stop the serving container before applying schema changes. See [release database setup](/docs/releases#database).

Mount runtime secret files read-only and read them through ordinary application code, or the optional [zev_env secret-file helper](/docs/configuration#environment). The variable passed to `zev_env:secret_file/1` holds the mounted file’s path; your application decides how the returned secret is used. Grant UID 1000 permission to read the file. Keep secret bytes out of logs, image layers, and source control.

## 5. Prepare the host {#hosting}

Choose how your host restarts the container, collects standard-output logs, stores backups, and supplies configuration and secrets. Put the app behind [HTTPS](/docs/https-deployment) and configure the browser’s public origin explicitly. A proxy on the host can use the loopback port above. A proxy in another container needs a private network connection to the app’s listener; its own loopback address points to itself.

Rebuild after code or dependency changes, check the new image locally, and replace the serving container while retaining its persistent storage and configuration. This recipe packages and runs an app; it does not provision a host or publish an image.
