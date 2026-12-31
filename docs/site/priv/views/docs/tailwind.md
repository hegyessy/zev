## 1. Add Tailwind {#setup}

You will style a nested component and package its CSS in a release. Tailwind builds a stylesheet from class names in your [templates](/docs/glossary#template); visitors receive ordinary CSS. Its standalone compiler needs no JavaScript runtime.

Use matching CLI and app libraries.

<div class="code-block terminal"><div class="code-label">Terminal · parent folder for your new app</div><pre tabindex="0"><code>zev new fieldnotes --tailwind --dry-run
zev new fieldnotes --tailwind
cd fieldnotes
zev server</code></pre></div>

The dry run previews files without creating them. The first build downloads the pinned compiler and verifies its checksum, which checks that its bytes match the expected download. Later builds reuse it. Open the printed address, then stop with `q().`.

For Supabase accounts and private records too, use `zev new tasknotes --supabase --tailwind`, with `--local-auth` if your application owns sign-in. See the [Supabase quick start](/docs/supabase#quick-start) for current availability and project setup.

For an existing app, run `zev add tailwind --dry-run`, then `zev add tailwind` in its folder. In a terminal, each command asks whether to enable Preflight; press Enter to keep it disabled. Use the same choice for the preview and actual setup. It adds the layout stylesheet link and imports existing `priv/static/site.css`. Conflicting files prevent any writes.

<details class="explainer"><summary>Custom layouts and build scripts</summary><p>Merge the generated files manually if you already have <code>rebar.config.script</code> or a custom layout. Place this link after existing styles: <code>{{data.snippets.tailwind_link}}</code>.</p></details>

Commit `assets/tailwind.css`, `tailwind.config`, `bin/tailwind`, and `rebar.config.script`. The compiler cache under `_build/tailwind/` and generated `priv/static/built/tailwind.css` are Git-ignored.

## 2. Style a nested component {#style}

With the server stopped, replace:

@snippet tailwind_home "priv/views/home.mustache"

Create `priv/views/components/` and add these files. A [partial](/docs/glossary#partial) is a reusable template; the card includes the badge.

@snippet tailwind_card "priv/views/components/member_card.mustache"

@snippet tailwind_badge "priv/views/components/member_badge.mustache"

Run `zev server`. Expect a green card with a rounded badge. Change `p-6` to `p-8` in the card and save; padding increases after compilation. Template and style saves preserve application state.

## 3. Understand class discovery {#discovery}

@snippet tailwind_css "assets/tailwind.css · generated source"

The compiler scans `priv/views` and `src`, including nested partials and Erlang strings. Use complete names: `bg-green-800` can be discovered; `bg-{{data.snippets.tailwind_dynamic}}-800` cannot. For a finite dynamic set, add `@source inline("bg-green-800 bg-gray-800");`.

Keep additional CSS imports under `assets/` for reload tracking. Source paths are relative to this CSS file.

<details class="explainer"><summary>Choose Tailwind’s browser reset</summary><p>Preflight resets browser defaults, including heading sizes, list markers, margins, and image sizing. <code>zev new --tailwind</code> enables it and generates a smaller <code>priv/static/site.css</code>. <code>zev add tailwind</code> asks in a terminal and defaults to No, preserving existing CSS. Answer Yes to enable the reset; review headings, lists, forms, borders, and spacing afterward.</p><p>Use <code>zev add tailwind --preflight</code> or <code>zev add tailwind --no-preflight</code> to skip the question, including with <code>--dry-run</code>. Without a flag, noninteractive commands disable Preflight. To enable it after setup, replace the theme and utilities imports in <code>assets/tailwind.css</code> with <code>@import "tailwindcss" source(none);</code>, keeping the source lines and existing stylesheet import.</p></details>

## 4. Recover from an error {#errors}

Add `@import "./missing.css";` to `assets/tailwind.css`. Expect a terminal error and the last successful page and stylesheet. Remove it and save; the next successful build publishes your changes.

For download failures, check your network and retry. A checksum mismatch fails compilation; remove that cache entry and retry a trusted download. Restart the server after changing build configuration or the compiler version.

## 5. Build and maintain it {#release}

<div class="code-block terminal"><div class="code-label">Terminal · fieldnotes folder, server stopped</div><pre tabindex="0"><code>zev build
zev release</code></pre></div>

Expect minified CSS in the release. Compiler errors fail the build; the deployed app needs no compiler.

To upgrade, stop the server, update the exact version and platform checksums in `tailwind.config` from an [official release](https://github.com/tailwindlabs/tailwindcss/releases), rebuild, and test your pages. Ze'ev upgrades preserve your Tailwind version. See [class discovery](https://tailwindcss.com/docs/detecting-classes-in-source-files) and [browser requirements](https://tailwindcss.com/docs/compatibility).
