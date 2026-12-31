Split your CSS into source files and build one smaller stylesheet with esbuild. This recipe needs Deno 2.9 or newer on development and build computers; the packaged Erlang app serves the result without Deno.

## 1. Configure the tool {#setup}

In `fieldnotes/`, check `deno --version`, then create `deno.json`:

@snippet asset_build_config "deno.json"

This pins esbuild and defines `deno task assets`. Merge these entries if you already use Deno.

## 2. Create source CSS {#source}

Create the private `assets/` folder at the app root and add:

@snippet asset_build_css "assets/cards.css"

@snippet asset_build_card_css "assets/card.css"

Create the notebook image, then append this separate reading-list card to `priv/views/home.mustache`:

@snippet assets_svg "priv/static/images/notebook.svg"

@snippet asset_build_markup "priv/views/home.mustache · append"

## 3. Add the build script {#script}

Create `scripts/build-assets.js`, then append the ignore entries to `.gitignore`:

@snippet asset_build_script "scripts/build-assets.js"

@snippet asset_build_ignore ".gitignore · append"

The script requires one non-empty CSS output. It writes outside the public folder, then renames the complete file over `priv/static/built/cards.css`, so readers see either the old file or the whole new one. Compiler failures keep the previous CSS. Keep the temporary file and destination on the same filesystem. `../images/notebook.svg` resolves relative to the finished stylesheet, and source files stay outside the public folder.

## 4. Build and check the card {#development}

From `fieldnotes/`, run:

@snippet asset_build_install "Terminal · fieldnotes"

Expect `Built priv/static/built/cards.css`. The first build downloads tools and creates `deno.lock`, which records dependency versions and integrity checks. Keep it in version control with `deno.json`, the sources, the script, the template change and the image.

Add this after the existing stylesheet link in your layout's `<head>`:

@snippet asset_build_link "priv/views/layouts/site.mustache · inside head"

Visit `http://127.0.0.1:4000/` with the server running. Expect a reading-list card with a green border and the notebook image. Edit `assets/card.css` and run `deno task assets` again; Ze'ev reloads the finished output. Saving source CSS alone does not run the script.

## 5. Build before packaging {#release}

Replace the generated `profiles` entry in `rebar.config`, or merge the hook into your existing `prod` profile:

@snippet asset_build_hook "rebar.config · production profile"

Run `zev release` from `fieldnotes/`. The hook runs `deno task --frozen assets` before production compilation and rejects a missing or changed lock. A successful release includes the finished CSS and image. Deploy only after a successful build; a failed build can leave files from the last successful build in place.

For ordinary development builds, run the asset task yourself. To remove this recipe, move the styles you need into `site.css`, then remove the added link, hook, script, source files and generated CSS. Keep the Deno files if other tools use them.
