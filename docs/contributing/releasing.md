# Prepare a coordinated release

Audience: Maintainers; publishing procedure, not application deployment. User-facing guidance lives in the [documentation site](http://localhost:8080/).

Ze'ev packages release together. `apps/zev/src/zev.app.src` is the version source
of truth. Run tests and release commands locally. GitHub hosts the repository,
release PRs, and tags; no GitHub Actions workflow runs on pushes or merges.
Hosted CI is deferred until the project needs it.

The [versions and compatibility guide](http://localhost:8080/docs/versioning)
owns the public versioning policy. During `0.x` development, compatible fixes
increase the patch number; features and breaking changes increase the minor
number. After `1.0.0`, breaking changes increase the major number. Each release
batch gets one bump, based on its highest-impact change. Internal work alone
does not produce an automatic release.

## Classify a pull request

In the GitHub PR sidebar, choose exactly one release-impact label before review:

| Label | Meaning |
| --- | --- |
| `release:fix` | A compatible bug fix |
| `release:feature` | A new public capability |
| `release:breaking` | An existing app needs edits or migration steps |
| `release:internal` | Documentation, tests, CI, or compatible private refactoring |

Review the label alongside the code and upgrade notes. Exported functions,
configuration, CLI commands, generated apps, adapter contracts, minimum runtime
requirements, and saved-data formats are part of the public contract. A fix
that requires app changes is breaking. Multiple breaking PRs in one `0.x`
release still produce one minor bump. Generated release PRs receive
`release:internal` automatically.

## Set up release labels

In `hegyessy/zev` on GitHub, open **Issues → Labels → New label** and create the
four names above. The local release command reads them through your GitHub CLI
login.

## Set up local tools

Use a clean framework checkout on macOS for the Homebrew installation checks.
Install Erlang/OTP 28, rebar3, Git, the GitHub CLI (`gh`), and the
[browser test tools](documentation.md#browser-test-tools). The integration
helper also needs Xcode Command Line Tools; see the
[native build requirements](documentation.md#verify-the-change).

Authenticate with an account that can push and merge PRs in `hegyessy/zev` and
`hegyessy/homebrew-tap`, and push to `hegyessy/zev-registry`:

```sh
gh auth login
gh auth setup-git
```

`gh auth setup-git` lets the release tool's HTTPS clones use that login.
No release app or Actions secrets are required.

Publishing packages also needs the registry signing key at
`~/.config/zev/registry_private_key.pem`. Set `ZEV_REGISTRY_KEY` to use
another path. Restore a missing key from its backup. Every app trusts this
key, so a new one would make them reject the registry. Keep it out of every
repository. Elixir and Hex are not required.

Use one clean framework checkout for the whole release. Commit edits and move
untracked files and local `_checkouts` dependency overrides out of the project
first. From its root, choose where to keep logs and screenshots.

```sh
export RELEASE_LOG_DIR="$PWD/_build/release-logs"
export DOCS_SCREENSHOTS="$RELEASE_LOG_DIR/docs-screenshots"
escript scripts/release doctor
```

The setup check reports access to the three repositories, compares the signing
key with the public key given to new apps and runs local recovery tests. It does not create a PR or release. Keep these environment variables set
in the terminal used for the remaining steps.

## Prepare and review

1. Add user-facing changes to `CHANGELOG.md` under `Unreleased`.
2. Commit and merge those changes into `main`. From the framework root, run
   `escript scripts/release prepare`. It creates a release PR from published
   `main` and prints its URL. Omit the version for automatic version selection.
3. Review the generated `release/vVERSION` PR. It updates manifests, internal
   dependency pins, scaffolding, CLI expectations, current guide links, the
   changelog, and the release-history catalog. It includes a new release page
   and `.release/notes.md`, which becomes the GitHub release body.
4. Edit the release notes and generated site page for compatibility changes,
   runtime requirements, and extra upgrade steps. Check current guide wording.
   Commit and push any edits, run the local validation below, then merge.

Check out the release PR and validate it from the framework root, replacing
`NUMBER` with its PR number:

```sh
gh pr checkout NUMBER
escript scripts/release validate
```

The command prints its plan, each check's log path, what ran or was reused,
the elapsed times and how many checks remain. While distribution runs, open
another terminal in the same checkout and run
`tail -f _build/release-logs/distribution.log`. Common Test also writes individual
case logs under `tools/integration/_build/test/logs/`. Review the results and
screenshots, record the tested commit in the PR and merge it after review.
If the candidate changes, run validation again before merging.

### What a successful check covers

| Local check | Coverage |
| --- | --- |
| Automation, metadata, metadata tests, docs and EUnit | Release recovery, pins, guide links, snippets and the framework tests |
| Installed CLI | A packaged launcher outside the source tree and an app it generates |
| Distribution with integration | Independent consumers, generated app, fresh clone with unchanged lockfile, upgrade, skills, CLI commands, user guides, README app, docs CLI, Supabase setup, generators, blog, static export, reload, HTML, manifest and Tailwind |
| Optional libraries and durable sessions | Separate apps using the guide dependencies, persistence across restarts and Chromium/WebKit checks |
| Live, assets, asset processing, Markdown and content | Component behavior, files, rendering and collections in installed apps |
| Docs browser | The running site and browser assertions, with a test build available even after resuming in a fresh checkout |

Distribution runs the user guides and blog once. The user guides build
Folio through all fourteen chapters with the candidate packages, including
two writers, revoked access, draft recovery and OTP release assembly. See
[the deployment checks](documentation.md#folio-release-checks) for the
separate hosting exercise. The separate content check
uses `escript scripts/test_content --collections`. On their own,
`scripts/test_docs.sh` and `escript scripts/test_content` still include the
guides and the blog respectively. Browser checks use their normal engine
lists even if you previously narrowed `ZEV_TEST_BROWSERS`.

The distribution check includes Supabase starters: it packages source and
release-prepared CLIs, generates both account modes, and verifies that the apps
build without dependency edits.
Release preparation keeps the starter’s selected version and the guides’
availability notice together; this check needs no hosted project or credentials.

Automatic selection uses the published tag matching the current package
version as its baseline. It examines first-parent commits on `main` after that
tag and the merged PRs that introduced them. Rebase-merged PRs are counted once,
and missing, conflicting, or misspelled release labels stop preparation with the
PR number to fix. Direct commits without an associated merged PR require
maintainer review and an explicit version. A missing published baseline tag
blocks automatic preparation until the previous publication is completed.

The first automatic preparation after the alpha series removes the prerelease
suffix, producing `0.1.0`. This establishes the development baseline without
requiring labels on historical alpha PRs. It still requires release notes under
`Unreleased`, review, and successful release validation. Existing alpha releases
and tags are preserved. Finish an existing open alpha release PR first:
automatic preparation returns that PR without replacing its version or notes.

For an intentional override, run `escript scripts/release prepare 1.0.0`, using
the intended version without `v`. This is how maintainers deliberately
adopt the stable API commitment; automatic `0.x` bumps never promote to `1.0.0`.
An override remains subject to increasing-version, immutable-tag, single-open-
release, review, and validation checks. To recover a branch pushed before PR
creation was interrupted, prepare again with its original explicit version.

**Merging does not publish anything.** Run the publication commands below when
you want to release. Preparation preserves previous release
pages, historical snippets, and lockfiles.
Repeating preparation for an open release PR returns that PR and preserves edits.
Do not queue multiple releases at once; finish or resolve the current one first.

## Publication and follow-ups

After merging the release PR, return to an up-to-date `main` checkout and run
these commands from the framework root, using the same PR number:

```sh
git switch main
git pull --ff-only
escript scripts/release publish --pr NUMBER
escript scripts/release finish --pr NUMBER
```

`publish` checks that the release PR came from this repository and merged
into `main`. It checks out the actual merge commit, verifies its ancestry
and release plan, and checks every candidate result before tagging. A merge
commit with the same Git tree (the same files and modes) can reuse the
reviewed results even though its commit ID differs. Missing or mismatched
checks run in that temporary checkout. A failure stops publication. An
existing tag must already point at the right commit. Versions containing a
prerelease suffix produce GitHub prereleases.

After tagging, `publish` builds every package from the tagged checkout and
pushes the signed registry files to `hegyessy/zev-registry`. Render deploys
that push. The command waits up to 15 minutes for the registry to serve the
new packages before creating the GitHub release. If the deploy is late, check
it on Render and repeat the command. An unchanged package is skipped. A
published version is never replaced; if its contents differ, release a new
version.

`finish` checks the release and tag, then runs independent packages, the
fresh-clone and lockfile checks, optional libraries and durable sessions
against the registry. Each check first compares the published packages with the
released source, then installs them.
Local fixture results cannot satisfy them. To run just those checks from a
clean checkout at the published commit, use
`escript scripts/release validate --published`.

The Homebrew follow-up updates the formula version, tag, exact revision and
README links. It checks Ruby syntax and style, builds from source and tests
the installed package and CLI before marking the PR ready. The installed tap
must be clean. A change to the follow-up head or installed files invalidates
the corresponding results.

The follow-up PR starts as a draft and remains open if verification fails. Merges
use the exact tested head SHA. Repository branch-protection requirements still
apply. A Homebrew upgrade changes the global CLI; existing applications still
need the dependency upgrade described in the release notes.

## Resume an interrupted release

Read the last check's log before retrying. Running that check again replaces
its log. Fix the cause and repeat the interrupted command with the original
release PR number. For example, if the installed CLI check failed after a
successful publication, run just the following command from the framework root.

```sh
escript scripts/release finish --pr NUMBER
```

Expect the published checks and unchanged Homebrew checks to say `Reused`.
The CLI test runs again. Reinstalling the formula requires both installation
tests again. If publication stopped earlier, run
`escript scripts/release publish --pr NUMBER` first.

Each successful check writes one local result under
`_build/release-evidence/VERSION/` in the checkout that started the command.
Keep these files local and under your control. Losing them costs a rerun.
The tool compares the tree including dependency pins and lockfiles, release
plan, stage, required checks, command and options, runtime, platform and tool
versions. Browser checks include the actual browser versions. Published
checks also require the exact revision. A changed tree invalidates candidate
results conservatively. A missing or corrupt file reruns that check.

There is no outer 30-minute timer for the full suite. Each distribution run
has 65 minutes, including its 60-minute Common Test limit. Other release
checks have 35 minutes each. Individual scenarios retain their own limits.
An interrupted or timed-out check lacks a completed result. The runner
requires a successful exit and a final confirmation from the tool. If an
updated tool changes its success message, inspect the log before updating
the check. Before tagging, use the same release tooling that was reviewed
in the release PR. After publication, a tooling fix on an updated, clean
`main` can run `finish` for the original PR. The changed tool invalidates
the affected results and leaves the published revision intact. Never
interrupt validation to skip work.

To deliberately discard prior results, add `--force` to the end of the
command for the stage you are repeating. Choose one of these commands.

```sh
escript scripts/release validate --force
escript scripts/release validate --published --force
escript scripts/release publish --pr NUMBER --force
escript scripts/release finish --pr NUMBER --force
```

The last two still perform publication or installation and follow-up work.
Forcing validation leaves immutable tags and completed merges alone.

Retrying verifies the existing tag and release, reuses existing follow-up
branches and PRs, and skips already merged
follow-ups. It can recover if a run stopped after pushing a branch or tag but
before creating its PR or release. It refuses conflicting tags, closed unmerged
follow-ups, unrelated branch changes, version downgrades, and obsolete release
plans. A tag that points to the wrong commit needs maintainer investigation;
the automation will not replace it.

## Local tools

From the framework root, check current pins and preview version-only changes:

```sh
escript scripts/release_metadata --check
escript scripts/release_metadata --version 0.1.0-alpha.9 --dry-run
```

The check prints the current release version. The preview lists the files it
would update without writing them; replace `0.1.0-alpha.9` with the proposed
version. To apply those edits locally, omit `--dry-run`. Existing pin drift
blocks the update. Historical release pages, history snippets, changelog,
and lockfiles retain their existing bytes.

The metadata tool builds the private `tools/` project with OTP 28+ and `rebar3`
on PATH. Its first run fetches the project's pinned dependency; subsequent
checks can run offline. Metadata uses the pure `tools/` project; it does not
build the native integration helper, need Python, or start the framework.
Use `--root /path/to/checkout` to target another source copy, or `--json` for
machine-readable output. Release coordination and integration checks also use
Erlang; no maintained tooling requires Python.

For automation development:

```sh
escript scripts/test_release_automation
escript scripts/release_metadata --test
escript scripts/check_docs
escript scripts/test_installed_cli
escript scripts/test_distribution --integration
```

The automation tests use disposable local Git repositories to exercise tag
immutability, interrupted publication, draft follow-up recovery, version
ordering, and preservation of historical docs and standalone pins. The recovery
check reports passed EUnit tests and Common Test cases. It uses
the same private integration project and native build requirements as the
installed-CLI check.
The installed-CLI scenario uses the private `tools/integration/` project and its
[native build requirements](documentation.md#verify-the-change). A successful
run reports one passed Common Test scenario; logs are under
`tools/integration/_build/test/logs/`. It builds generated consumers from a
temporary local registry. To check a real installation against published
dependencies, use `escript scripts/test_installed_cli --command /path/to/zev`.
`escript scripts/release` also exposes `prepare [VERSION]`, `publish --pr NUMBER`,
`finish --pr NUMBER`, `validate`, and `doctor`. The first three write to GitHub
using your login; `finish` also installs or reinstalls the Homebrew package.
`validate` requires a prepared release checkout and the tools/browser
environment described in [documentation ownership](documentation.md#verify-the-change).
See [documentation sources](../README.md) for the canonical guide locations.

Omit `VERSION` from `escript scripts/release prepare` to use automatic selection;
`prepare auto` is equivalent. These commands write to GitHub. The metadata
tool's `--next` helper only generates disposable successors for upgrade tests;
it does not classify changes or choose a public release version.
