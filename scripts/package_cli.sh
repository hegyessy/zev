#!/bin/sh
# Assemble the standalone CLI; no framework checkout is needed after installation.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$#" -ne 1 ]; then
    echo 'Usage: scripts/package_cli.sh DESTINATION' >&2
    exit 1
fi
DEST=$1
if [ -e "$DEST" ]; then
    echo 'Destination already exists; choose a new directory.' >&2
    exit 1
fi
mkdir -p "$DEST/bin"
cp -R "$ROOT/apps/zev_cli/src" "$DEST/src"
cp -R "$ROOT/apps/zev_cli/priv" "$DEST/priv"
cp "$ROOT/LICENSE" "$DEST/LICENSE"
cp "$ROOT/apps/zev_cli/priv/bin/zev-global" "$DEST/bin/zev"
cp "$ROOT/apps/zev_cli/priv/bin/zev-global.escript" "$DEST/bin/zev.escript"
chmod 755 "$DEST/bin/zev"
# The stamp describes the packaged bytes, including uncommitted source changes.
# Doctor can distinguish old, unstamped installations from modified packages.
REVISION=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)
erl -noshell -eval '
    [Dest, Revision] = init:get_plain_arguments(),
    Files = [{filename:basename(P), crypto:hash(sha256, begin
        {ok, Bytes} = file:read_file(P), Bytes end)} ||
        P <- lists:sort(filelib:wildcard(filename:join(Dest, "src/*"))),
        filelib:is_regular(P)],
    ok = file:write_file(filename:join(Dest, "source-stamp.term"),
        io_lib:format("~tp.~n", [#{revision => Revision, files => Files}])),
    halt().
' -extra "$DEST" "$REVISION"
