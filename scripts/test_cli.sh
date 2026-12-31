#!/bin/sh
# End-to-end CLI contract, including a portable app and a native OTP release.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/zev-cli-smoke.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM

cd "$WORK"
"$ROOT/bin/zev" new cli_smoke --dry-run
test ! -e cli_smoke
"$ROOT/bin/zev" new cli_smoke
test ! -d cli_smoke/vendor
test ! -e cli_smoke/rebar.lock
# Move the project to prove there is no dependency on its original location.
mv cli_smoke 'moved project'
cd 'moved project'
bin/zev g page members/show --path /members/:id
bin/zev g page about --dry-run
test ! -e src/cli_smoke_about_page.erl
bin/zev g page manual --no-route
if bin/zev g page duplicate --path /members/:name; then
    echo 'Expected duplicate path rejection' >&2
    exit 1
fi
test ! -e src/cli_smoke_duplicate_page.erl
# Find the project root even when invoked inside an application subdirectory.
cd src
../bin/zev test
cd ..
bin/zev release
test -x _build/prod/rel/cli_smoke/bin/cli_smoke
test -z "$(find _build/prod/rel/cli_smoke/lib -maxdepth 1 -name 'zev_cli-*' -print)"
test -z "$(find _build/prod/rel/cli_smoke/lib -maxdepth 1 -name 'zev_dev-*' -print)"
# Verify the CLI propagates a failed rebar3 command's exit status.
printf '%s\n' 'intentionally invalid Erlang' > src/cli_smoke_broken.erl
if bin/zev build; then
    echo 'Expected failed compilation to produce a nonzero exit status' >&2
    exit 1
fi
cd "$WORK"
'moved project/bin/zev' new second_app
test -f second_app/src/second_app.erl
printf '%s\n' 'CLI smoke test passed: generation, relocation, EUnit, release, exit status, and packaged dependencies.'
