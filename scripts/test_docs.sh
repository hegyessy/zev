#!/bin/sh
# Follow the cumulative tutorial, then the README's independent minimal app.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case "$#" in
    0) escript "$ROOT/scripts/test_user_guides" ;;
    1) test "$1" = --readme-only || exit 1 ;;
    *) exit 1 ;;
esac
WORK=$(mktemp -d "${TMPDIR:-/tmp}/zev-docs-tutorial.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM

cd "$WORK"
"$ROOT/scripts/package_cli.sh" "$WORK/cli"
PATH="$WORK/cli/bin:$PATH"
export PATH
# Check the README's garden app using the generated page tests.
cd "$WORK"
zev new garden --minimal
cd garden
bin/zev add html
escript "$ROOT/scripts/prepare_docs_tutorial" minimal "$PWD"
bin/zev test
printf '%s\n' 'README minimal app passed.'
