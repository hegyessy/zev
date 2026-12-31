Ze'ev packages share one version. When you upgrade an app, use the same
version for every Ze'ev dependency, including optional libraries.

## Read a version {#numbers}

A plain version such as `0.2.3` has three parts called major, minor and patch.
Ze'ev follows [Semantic Versioning](https://semver.org/), with an explicit
compatibility policy during initial development.

Major version zero means the framework is still being designed. A version such
as `0.20.0` is a normal development release without an `alpha` suffix.
Release `0.1.0` establishes the first plain development baseline after the alpha
series. Older alpha tags and release notes remain available unchanged. See
[release history](/docs/release-history) for published versions.

## Upgrade during development {#development}

During `0.x` development, patch releases preserve application compatibility.
A new feature or a breaking change increases the minor number and resets the
patch number to zero. A breaking change means an app using the previous release
needs edits or migration steps to adopt the new behavior.

| Work since the previous release | Example next version |
| --- | --- |
| Compatible bug fixes | `0.1.3` to `0.1.4` |
| New public features | `0.1.3` to `0.2.0` |
| Breaking public changes | `0.1.3` to `0.2.0`, with upgrade instructions |
| Documentation, tests, CI, or compatible internal refactoring alone | No automatic release |

For example, suppose you have a directory app built with `0.1.3`. A fix to an
HTTP response that preserves the documented API can ship as `0.1.4`. A later
redesign of the configuration map ships as `0.2.0`, with notes showing how to
update the app's configuration. If that release also contains nine other
breaking changes, its version is still `0.2.0`. One batch gets one version bump.

Public behavior includes exported functions, configuration, CLI commands,
generated applications, adapter contracts, supported runtime requirements,
and saved-data formats. Reorganizing private modules without changing those
contracts is an internal change. A bug fix that requires application edits must
be classified as breaking even if the original behavior was unintended.

For a generated app, start in the app folder with your work saved in Git. Updating the installed CLI leaves the app's dependencies
and database unchanged.

1. Run `bin/zev upgrade --dry-run` to see the proposed version and affected packages.
2. Review the [release history](/docs/release-history) for changes between your
   current and target versions. Check for required app edits or database migrations.
3. Run `bin/zev upgrade` to update the dependencies and lockfile and run the app's
   tests. To select a specific version, supply it after `upgrade` in
   both commands.
4. Review the changes before committing. If tests fail, the updated files stay
   in place. Follow the printed recovery steps or fix the app and run `bin/zev test`.

See [the upgrade command](/docs/cli#upgrade) for supported project layouts.

The `bin/zev upgrade` command follows SemVer ordering, including
numeric prerelease identifiers (`alpha.10` follows `alpha.9`). By default, apps
whose Ze'ev versions have no prerelease suffix stay on releases without a suffix.
Apps using prereleases can also select newer prereleases. An explicit version
can opt into a prerelease. The command refuses a target older than any current
version. This selection policy does not change the compatibility promises above.

## Adopt a stable API {#stable}

Moving to `1.0.0` is an intentional maintainer decision to adopt the normal
SemVer compatibility commitment. Automatic version selection stays in `0.x`
until that decision is made.

From `1.0.0` onward, compatible fixes increase the patch number, compatible new
features increase the minor number, and breaking changes increase the major
number. For example, a breaking change after `1.2.3` produces `2.0.0`.

## Prepare a release {#preparation}

The local release command uses reviewed PR labels to distinguish fixes,
features, breaking changes, and internal work. It considers merged changes
since the previous release and chooses one version for the whole batch. Missing
or conflicting labels stop automatic preparation so a maintainer can classify
the change.

Preparation opens a release PR for review. After local validation and merge,
a maintainer explicitly runs the local publication command. That command tests
the merged commit before tagging it. Merging alone does not publish anything.
An existing open release PR is reused without replacing its edits.

Maintainers can follow the
[release preparation instructions](https://github.com/hegyessy/zev/blob/main/docs/contributing/releasing.md)
for label names, deliberate version overrides, and recovery.
