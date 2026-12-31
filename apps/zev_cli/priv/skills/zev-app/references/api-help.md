# Look up the installed contract

From the app root, run `bin/zev build` or `rebar3 compile`. Read the needed
function, type, or callback rather than dumping a module's reference.

For a one-shot function lookup without starting the app or a listener:

```sh
erl -noshell -eval 'code:add_paths(filelib:wildcard("_build/default/lib/**/ebin")), ok = c:h(zev_http, form, 1), halt().'
```

The recursive path covers every dependency. Use the
profile you compiled (`default` above). Replace `c:h(...)` with:

- `c:ht(zev_http, context, 0)` for a type.
- `c:hcb(zev_page, render, 1)` for a behaviour callback.
- `c:h(zev_html)` for an overview when selecting a library.

In an Erlang shell, use `h/3`, `ht/3`, or `hcb/3` without `c:`. Structured
consumers use `code:get_doc(Module)` and select the needed entry by kind/name/arity;
avoid printing the entire result.

## Missing or hidden help

Check `code:which(Module)` to confirm the loaded package. Missing docs can mean
an older release, `no_docs`, or stripped BEAM chunks. Find the matching module
under `_build/` (for example `rg --files -L --no-ignore _build/default/lib | rg '/zev_http\.erl$'`)
and read only the relevant export, spec, documentation, and implementation.
`hidden` marks an internal API; find the public entry point instead.

For complete workflows, use the **same pinned revision** of
`hegyessy/zev`: `docs/site/priv/views/docs/` holds guides and
`docs/site/priv/docs/snippets/` their tested code. Packages may omit these files;
use an existing framework checkout or fetch the specific files at the locked
revision. Do not substitute `main` for an older dependency.
