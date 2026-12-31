# Test the unreleased Supabase starter

Audience: Ze’ev contributors reviewing unreleased work. Application developers
should follow the [Supabase guide](http://localhost:8080/docs/supabase). This
preview procedure is unnecessary once the matching CLI release is published.

## Build the preview CLI

Use OTP 28 and rebar3. Check out the PR or source revision under review in the
Ze’ev repository. From that checkout, package the CLI into a new directory:

```sh
scripts/package_cli.sh "$HOME/.local/share/zev-supabase-preview"
export PATH="$HOME/.local/share/zev-supabase-preview/bin:$PATH"
```

The destination must not exist; choose another name in both commands if needed.
Packaging uses this checkout’s generator and templates without publishing them
or replacing a Homebrew installation. Use a different projects folder to follow
the ordinary [generated-app walkthrough](http://localhost:8080/docs/supabase).
The CLI selects dependencies automatically; do not edit the generated
`rebar.config` to make the preview build.

## Keep the reviewed runtime available

`apps/zev_cli/priv/supabase/runtime-pin.term` is maintainer metadata. During
unreleased runtime development it points to an immutable commit that contains
the APIs used by the starter. The source generator pins the full selected
framework dependency set to that commit, because those packages may otherwise
still refer to the preceding published release.

When changing runtime APIs, commit the tested runtime first, update this pin,
and test the generated application through the packaged CLI. Make the commit
available on the PR branch before asking reviewers to try it. Template-only
changes can retain a compatible runtime pin. Developers following the ordinary
walkthrough never need to choose or substitute this commit.

When returning from a release tag to a preview commit, update
`docs/site/priv/views/supabase/availability.mustache` in the same change. Restore
the notice “These account features are awaiting release.” and link to this
preview procedure. The metadata check requires the notice and runtime pin to
agree; describe the current preview’s additions in its PR and changelog.

A preview app is a disposable source-testing app. `zev upgrade` handles released
dependencies; it deliberately does not guess how to migrate source pins. After
publication, generate a fresh app with the released CLI for the public journey.
For an existing source-testing app you intend to retain, review dependency and
application changes explicitly instead of treating it as a released installation.

## Verify the release transition

From the framework root on OTP 28:

```sh
escript scripts/release_metadata --test
escript scripts/test_supabase_setup
```

The metadata check keeps source previews unchanged when the version does not
change, and checks coordinated release preparation in a disposable copy. The
installed starter check packages a separate CLI and exercises both account
modes, including a release-prepared fixture. Its local test tag represents the
prepared release; it is never published. Generated dependencies and the visible
guide availability must agree without hand-editing an app’s dependency file.

For changes to authentication, persistence or application behavior, also run
`escript scripts/test_supabase_accounts`. The
[documentation maintenance guide](documentation.md#supabase-guide-verification)
explains its disposable services and browser requirements. Documentation changes
use that guide’s ordinary documentation checks.

Release preparation replaces the shared Supabase availability notice with the
matching installation guidance and switches the starter to its release tag.
Inspect the rendered generated-app guide, the existing-app reference and the
created app’s documentation as part of release review. Historical research notes
retain their original source-only status. Follow the
[release procedure](releasing.md) for validation and publication; these preview
commands publish nothing.
