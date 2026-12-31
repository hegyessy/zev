%% An optional renderer wrapper. One immutable snapshot owns the underlying
%% prepared templates and the public slug index. No processes or mutable cache.
-module(zev_content).
-moduledoc """
Publishes a template directory as articles, adjacent assets, and read-only data.

Wraps `zev_renderer` in one immutable snapshot of prepared templates, published
slugs, metadata, and asset responses. `load/2` loads independently; `prepare/2`
serves renderer registrations. Bind a public `path` once in `load/2`, then pass
that snapshot to `routes/2`; article URLs, layouts, styles, and listings share it.
Use `find/2` and `list/2` to read published articles directly from the snapshot,
or `find/3` and `list/3` to read the collection selected by a request.
Rendering and front-matter parsing remain optional choices.

Drafts are excluded from rendering, assets, and listings. Requests select loaded
slugs, never files. Snapshots remain valid until replaced; no processes or
mutable cache are maintained.
""".
-compile(warn_missing_doc).
-behaviour(zev_renderer).
-export([load/2, prepare/2, templates/1, render/3, metadata/2, routes/2, index_path/1,
    page/2, asset/3, find/2, find/3, list/2, list/3, entries/1]).

%% Explicit loading is usable independently of the framework's startup/reload.
-doc """
Loads `Directory` into a prepared snapshot without starting a process.

Accepted options:

- `renderer => {Module, DeclaredOptions}` (required): must export `prepare/2`,
  `templates/1`, `render/3`; optional `metadata/2` supplies publishing fields.
  Prepares the namespace directory, not the entire views root.
- `prefix`: optional namespace beneath `Directory`, such as `~"articles/"`;
  slash-separated ASCII letters, digits, underscores, or hyphens, ending in `/`.
  Omission loads `Directory` itself. Existing explicit renderer registrations
  can continue passing their views directory and namespace.
- `path`: optional decoded public route such as `~"/journal/:entry"`, with one
  final parameter and literal preceding segments. Include any hosting prefix
  here. The snapshot supplies canonical trailing-slash `url` metadata; static
  segments and slugs are percent-encoded exactly once with `zev_router:path/2`.
  Metadata `index_url` links to the literal prefix before the article parameter;
  `index_path/1` supplies its decoded route declaration.
  Use `routes(Snapshot, #{engine => Alias})` to register the same path.
- `layout`: default layout module, binary template name, or `false`.
- `layouts`: binary keys mapped to trusted layout modules, template names, or
  `false`. In path-bound collections an article's `layout` metadata selects an
  exact key. Unknown keys fail loading; no atoms are created from metadata.
- `max_asset_bytes`: positive total published asset byte limit, default
  16777216 (16 MiB).

Root templates default to their name as slug. Each nested bundle contains one
template named after its directory or `index`; the directory basename is its
default slug.
Metadata `slug` overrides it: valid UTF-8, 1..1024 bytes, excluding whitespace,
controls, path separators, `?`, `#`, `%`, and the values `.`/`..`.
Boolean `draft` defaults to `false`; `true` excludes the article.

Optional `date` must be a valid padded `YYYY-MM-DD`, or an RFC 3339 timestamp with
`T`/`t`, seconds, and an explicit `Z`/`z` or numeric timezone. Fractions may have
1..6 digits. Leap seconds and unknown offset `-00:00` are rejected. The original
binary `date` is preserved for display; `published_at` is its UTC Unix timestamp
in integer microseconds. A day means midnight UTC. Missing dates supply neither
field. Use `published_at` for chronological sorting; `date` retains text sorting.
Invalid metadata fails preparation even on drafts.

Only adjacent PNG, JPG/JPEG, GIF, WebP, AVIF, and ICO files in published bundles
become images. Path-bound collections also publish adjacent developer-owned CSS.
Their `styles` metadata is a list of exact adjacent CSS filenames, such as
`[~"post.css"]`; missing files and paths fail loading. Resolved canonical URLs
become metadata stylesheet defaults for the standard layout `head` slot.
Hidden entries, symlinks, deeper folders, and other formats are excluded. Names
start with an ASCII letter, digit, underscore, or hyphen and continue with those
characters or dots. Legacy collections without `path` retain renderer-provided
URL stylesheet metadata and publish only images.

Standalone example, with optional Markdown/front-matter libraries installed:

```erlang
Snapshot = zev_content:load("priv/content/posts", #{
    renderer => {zev_markdown, #{frontmatter => fun zev_frontmatter:parse/1}},
    path => ~"/journal/:entry"}),
Routes = zev_content:routes(Snapshot, #{engine => posts}),
Views = zev_view:middleware(#{engines => #{posts => {zev_content, Snapshot}}}).
```

Install `Views` in the application's HTTP pipeline and register `Routes`.
`welcome.md` then publishes at `/journal/welcome/`; adjacent assets for a bundle
`trip/index.md` publish beneath `/journal/trip/`. Renderer HTML policy is
unchanged: the example uses Markdown's default of escaping raw HTML.

Errors: `{invalid_option, content, Key, Reason}`,
`{missing_callback, Module, Function, Arity}`, `{invalid_content_directory, Path}`,
`{invalid_content_bundle, Name}`, `{ambiguous_content_bundle, Folder, OtherName, Name}`,
`{invalid_content_slug, Name, Slug}`, `{invalid_content_draft, Name}`,
`{duplicate_content_slug, Slug, OtherName, Name}`, `{invalid_content_asset_name, Name}`,
`{content_asset_size_limit, Name, Limit}`, `{invalid_content_route, Path}`,
`{invalid_content_date, Name, Value, expected_date_or_rfc3339_with_microsecond_precision}`,
`{unknown_content_layout, Name, Key}`, `{invalid_content_style, Name, Value,
expected_existing_adjacent_css}`, and `{invalid_content_styles, Name, Value,
expected_adjacent_css_names}`. Renderer/file errors propagate;
unavailable modules raise `{badmatch, {error, LoadReason}}`.
""".
-spec load(file:filename_all(), map()) -> map().
load(Directory, Options0) ->
    zev_options:allowed(Options0, [renderer, prefix, path, layout, layouts, max_asset_bytes], content),
    Options = zev_content_metadata:options(Options0),
    {Module, Declared} = case zev_options:required(Options, renderer, content) of
        {M, Config} when is_atom(M), is_map(Config) -> {M, Config};
        _ -> zev_options:require(false, content, renderer, expected_renderer_registration)
    end,
    Prefix = maps:get(prefix, Options, undefined),
    %% An explicit namespace retains its existing strict validation.
    zev_options:require(not maps:is_key(prefix, Options) orelse (is_binary(Prefix) andalso
        re:run(Prefix, <<"^[a-zA-Z0-9_-]+(/[a-zA-Z0-9_-]+)*/$">>, [{capture, none}]) =:= match),
        content, prefix, expected_namespace_prefix),
    Limit = maps:get(max_asset_bytes, Options, 16777216),
    zev_options:require(is_integer(Limit) andalso Limit > 0, content, max_asset_bytes, expected_positive_integer),
    {module, Module} = code:ensure_loaded(Module),
    [require_callback(Module, F, A) || {F, A} <- [{prepare, 2}, {templates, 1}, {render, 3}]],
    Root = case Prefix of
        undefined -> Directory;
        _ -> zev_content_assets:directory(Directory, Prefix)
    end,
    Files = case maps:is_key(path, Options) of
        true -> maps:from_list(zev_files:scan(Root));
        false -> #{}
    end,
    Prepared = Module:prepare(Root, Declared),
    Names = Module:templates(Prepared),
    true = is_list(Names) andalso lists:all(fun is_binary/1, Names),
    {Public, _} = lists:foldl(fun(Name, {Acc, Bundles}) ->
        {DefaultSlug, Bundle} = bundle(Name),
        Seen = case Bundle of
            false -> Bundles;
            _ ->
                case maps:find(Bundle, Bundles) of
                    {ok, Other} -> error({ambiguous_content_bundle, Bundle, Other, Name});
                    error -> Bundles#{Bundle => Name}
                end
        end,
        {add(Name, DefaultSlug, Bundle, Module, Prepared, Options, Files, Acc), Seen}
    end, {#{}, #{}}, lists:sort(Names)),
    Assets = zev_content_assets:load(Root, Public, Limit, maps:is_key(path, Options)),
    (maps:with([path, layout], Options))#{renderer => {Module, Prepared},
        articles => Public, assets => Assets}.

%% Loose templates are articles; a folder holds one same-named or index template.
bundle(Name) ->
    case filename:dirname(Name) of
        <<".">> -> {Name, false};
        Folder ->
            Base = filename:basename(Folder),
            case filename:basename(Name) of
                Base -> {Base, Folder};
                <<"index">> -> {Base, Folder};
                _ -> error({invalid_content_bundle, Name})
            end
    end.

-doc """
Renderer preparation callback. Equivalent to `load(Directory, Options)`.
""".
prepare(Directory, Options) -> load(Directory, Options).
-doc """
Returns published binary slugs in unspecified order. Draft templates are excluded.
""".
templates(#{articles := Articles}) -> maps:keys(Articles).

add(Name, DefaultSlug, Bundle, Module, Prepared, Options, Files, Acc) ->
    Meta = case erlang:function_exported(Module, metadata, 2) of
        true -> Module:metadata(Name, Prepared);
        false -> #{}
    end,
    Slug = maps:get(slug, Meta, DefaultSlug),
    %% A slug is one decoded route segment, never a filesystem path.
    case valid_slug(Slug) of
        true -> ok;
        false -> error({invalid_content_slug, Name, Slug})
    end,
    Article = (zev_content_metadata:prepare(Name, Bundle, Meta#{slug => Slug}, Options, Files))#{
        template => Name, bundle => Bundle},
    case maps:get(draft, Meta, false) of
        true -> Acc;
        false ->
            case maps:find(Slug, Acc) of
                {ok, #{template := Other}} -> error({duplicate_content_slug, Slug, Other, Name});
                error -> Acc#{Slug => Article#{metadata => (maps:get(metadata, Article))#{draft => false}}}
            end;
        _ -> error({invalid_content_draft, Name})
    end.

valid_slug(Slug) when is_binary(Slug), byte_size(Slug) > 0, byte_size(Slug) =< 1024 ->
    Slug =/= <<".">> andalso Slug =/= <<"..">> andalso
        is_list(unicode:characters_to_list(Slug)) andalso
        re:run(Slug, ~B"[\s\x00-\x1f\x7f/\\?#%]", [{capture, none}, unicode]) =:= nomatch;
valid_slug(_) -> false.

-doc """
Renders a published slug through the wrapped renderer with prepared options and
unchanged context, returning HTML byte iodata. Missing/draft slugs raise
`{unknown_template, Slug}`; renderer errors propagate.
""".
render(Slug, Ctx, #{renderer := {Module, Prepared}} = Loaded) ->
    #{template := Name} = article(Slug, Loaded),
    Module:render(Name, Ctx, Prepared).
-doc """
Returns published metadata for a slug, including its resolved `slug` and `draft => false`.
Bound snapshots include canonical `url`; dated articles include the original
`date` and normalized `published_at`. Bound stylesheet defaults are resolved
URLs; an article's `layout` metadata retains its allowlist key. `index_url` is
the encoded literal path before the final article capture, with no trailing
slash except at the root. It does not itself publish an index page.
Raises `{unknown_template, Slug}` for missing or draft slugs.
""".
metadata(Slug, Loaded) -> maps:get(metadata, article(Slug, Loaded)).
article(Slug, #{articles := Articles}) ->
    case maps:find(Slug, Articles) of
        {ok, Article} -> Article;
        error -> error({unknown_template, Slug})
    end.

-doc """
Returns the decoded index route path for a snapshot loaded with `path`.

For `~"/site/journal/:entry"` this is `~"/site/journal"`; `~"/:entry"` yields
`~"/"`. Register this path with an ordinary listing-page handler. Route paths
remain decoded: use article metadata `index_url` for encoded browser links.
No index page is published automatically by `routes/2`.
An unbound snapshot raises `{unbound_content_collection, index_path}`.
""".
-spec index_path(map()) -> binary().
index_path(#{path := Path}) -> zev_content_metadata:index_path(Path);
index_path(_) -> error({unbound_content_collection, index_path}).

-doc """
Returns a sorted list of `{page, Url}` and `{asset, Url}` entries published by
this bound snapshot. URLs are canonical, encoded browser paths; article URLs
end in `/`. Adjacent assets use the article's resolved slug, including overrides.

Drafts and private files are excluded. No index page is included: registering
an index handler remains the application's choice. The result retains the
snapshot's paths even if its source files later change.
An unbound snapshot raises `{unbound_content_collection, entries}`.
""".
-spec entries(map()) -> [{page | asset, binary()}].
entries(#{path := _, articles := Articles, assets := Assets} = Loaded) ->
    Pages = [{page, maps:get(url, maps:get(metadata, Article))} ||
        Article <- maps:values(Articles)],
    Files = [{asset, <<(maps:get(url, metadata(Slug, Loaded)))/binary,
        Name/binary>>} || {Slug, Name} <- maps:keys(Assets)],
    lists:sort(Pages ++ Files);
entries(_) -> error({unbound_content_collection, entries}).

%% Expands an explicitly declared route ending in its article parameter.
-doc """
Creates three GET routes: article without slash, canonical article with `/`,
and asset with an additional parameter. Pass a snapshot loaded with `path` to
derive all declarations from that binding. Alternatively, the legacy binary
`Path` must start with `/` and end in
`:parameter`, optionally followed by slashes. Example: `~"/journal/:entry"`.
The image parameter is `asset`, with underscores appended until unused.
Options/handler behavior: `page/2`.

Published non-slash paths redirect with 308, preserving query strings;
missing/draft slugs return 404. Invalid shapes raise `{invalid_content_route, Path}`.
Unrelated templates produce no routes.
""".
-spec routes(binary() | map(), map()) -> list().
routes(#{path := Path}, Options) -> routes(Path, Options);
routes(Path, Options) when is_binary(Path) ->
    Base = string:trim(Path, trailing, "/"),
    Parts = binary:split(Base, <<"/">>, [global]),
    case {Parts, lists:last(Parts)} of
        {[<<>> | _], <<":", Parameter/binary>>} when Parameter =/= <<>> ->
            Names = [Name || <<":", Name/binary>> <- Parts],
            Asset = asset_parameter(Names, <<"asset">>),
            Page = page(Parameter, Options),
            [{get, Base, Page}, {get, <<Base/binary, "/">>, Page},
             {get, <<Base/binary, "/:", Asset/binary>>, asset(Parameter, Asset, Options)}];
        _ -> error({invalid_content_route, Path})
    end.
asset_parameter(Names, Candidate) ->
    case lists:member(Candidate, Names) of
        true -> asset_parameter(Names, <<Candidate/binary, "_">>);
        false -> Candidate
    end.

%% The route and parameter name are declared by the application. Only this
%% collection's published slugs are reachable through this handler.
-doc """
Creates an article handler for binary capture name `Parameter`.

Options require atom `engine`, registered as `{zev_content, Snapshot}`, and accept
`data`, `layout`, `scripts`, `styles` from `zev_view:page/2`. Requests use that
engine's snapshot and standard view/layout rendering. Missing/draft slugs return
plain-text 404; published paths without `/` redirect with 308, preserving queries.
Bound snapshots also redirect alternate URL spellings to their canonical URL.
Explicit handler `layout` overrides an article's allowlisted layout, which
overrides the collection layout, then the site's layout. Explicit `styles`
overrides metadata styles; `[]` clears them. Layouts must include their `head`
slot to emit stylesheet links.

Errors: `{missing_content_parameter, Parameter}` for absent captures,
`{unknown_renderer, Engine}` for unknown aliases. Other renderer modules fail
the collection match.
""".
-spec page(binary(), map()) -> zev_http:handler().
page(Parameter, #{engine := Engine} = Options) when is_binary(Parameter), is_atom(Engine) ->
    %% Validate shared view options when declaring the route, not on a request.
    _ = zev_view:page(<<>>, Options),
    fun(#{params := Params} = Ctx) ->
        {?MODULE, #{articles := Articles} = Loaded} = zev_view:renderer(Ctx, Engine),
        case maps:find(Parameter, Params) of
            {ok, Slug} ->
                case maps:is_key(Slug, Articles) of
                    true -> canonical_page(Slug, presentation(Slug, Options, Loaded), Ctx, Loaded);
                    false -> zev_http:text(404, <<"Not Found">>)
                end;
            error -> error({missing_content_parameter, Parameter})
        end
    end.

presentation(Slug, Options, Loaded) ->
    Defaults = maps:merge(maps:with([layout], Loaded), maps:with([layout], article(Slug, Loaded))),
    maps:merge(Defaults, Options).

canonical_page(Slug, Options, #{request := #{path := Path} = Request} = Ctx, Loaded) ->
    Canonical = case maps:is_key(path, Loaded) of
        true -> maps:get(url, metadata(Slug, Loaded));
        false -> case binary:last(Path) of $/ -> Path; _ -> <<Path/binary, "/">> end
    end,
    case Path =:= Canonical of
        true -> (zev_view:page(Slug, Options))(Ctx);
        false ->
            Query = case maps:get(query_string, Request, <<>>) of
                <<>> -> <<>>;
                Value -> <<"?", Value/binary>>
            end,
            zev_http:redirect(308, <<Canonical/binary, Query/binary>>)
    end.

%% Only exact names captured in the published snapshot can be served.
-doc """
Creates an asset handler for article/asset capture names. Options follow
`page/2`, including its required content engine. Requests select exact loaded
`{Slug, Filename}` pairs without file access; missing pairs return 404.
Assets return 200 with their image or CSS content type, `cache-control: no-cache`, and
`x-content-type-options: nosniff`. Absent captures raise `{badkey, ParameterName}`.
""".
-spec asset(binary(), binary(), map()) -> zev_http:handler().
asset(Parameter, AssetParameter, #{engine := Engine} = Options)
        when is_binary(Parameter), is_binary(AssetParameter), is_atom(Engine) ->
    _ = zev_view:page(<<>>, Options),
    fun(#{params := Params} = Ctx) ->
        {?MODULE, #{assets := Assets}} = zev_view:renderer(Ctx, Engine),
        Key = {maps:get(Parameter, Params), maps:get(AssetParameter, Params)},
        maps:get(Key, Assets, zev_http:text(404, <<"Not Found">>))
    end.

%% Direct use retains a stable snapshot; request use follows the site's snapshot.
-doc """
Finds one published article by its decoded slug in a snapshot from `load/2`.
Returns `not_found` for missing or draft articles. The result includes
`slug`, `template`, the full `metadata` map and available `title`, `description`,
`date`, `published_at`, `tags`, `draft` and `url` fields.

    {ok, #{title := Title}} = zev_content:find(Loaded, ~"welcome").
""".
-spec find(map(), binary()) -> {ok, map()} | not_found.
find(#{articles := Articles}, Slug) ->
    case maps:find(Slug, Articles) of
        {ok, Article} -> {ok, summary(Article)};
        error -> not_found
    end.

-doc """
Looks up a published slug in the request's collection. Returns the same
article map or `not_found` as `find/2`. An unknown engine raises `{unknown_renderer, Engine}`.
""".
-spec find(zev_http:context(), atom(), binary()) -> {ok, map()} | not_found.
find(Ctx, Engine, Slug) -> find(snapshot(Ctx, Engine), Slug).

-doc "Select articles by exact field values, ordering and maximum result count.".
-type options() :: #{filter => map(), sort => [{atom(), asc | desc}], limit => 1..100}.
-doc "Published articles and whether additional matches exist.".
-type listing() :: #{data := [map()], meta := #{has_more := boolean()}}.

-doc """
Lists published articles in a snapshot from `load/2`. Each article has
the same fields as `find/2`. The `meta.has_more` flag indicates additional matches.

- `filter` defaults to `#{}`. Every named field must match exactly.
- `sort` defaults to `[{published_at, desc}]`. For each field, values in
  the requested direction precede `null`, then missing fields. Slugs
  break ties in ascending order. Use `[]` for slug order.
- `limit` defaults to 25 and accepts integers from 1 through 100.

Invalid options raise `{invalid_option, content, Key, Reason}`.
""".
-spec list(map(), options()) -> {ok, listing()}.
list(#{articles := Articles}, Options) ->
    zev_options:allowed(Options, [filter, sort, limit], content),
    Filter = maps:get(filter, Options, #{}),
    Sort = maps:get(sort, Options, [{published_at, desc}]),
    Limit = maps:get(limit, Options, 25),
    zev_options:require(is_map(Filter) andalso lists:all(fun is_atom/1, maps:keys(Filter)),
        content, filter, expected_atom_keys),
    check_sort(Sort, []),
    zev_options:require(is_integer(Limit) andalso Limit >= 1 andalso Limit =< 100,
        content, limit, expected_1_to_100),
    Fields = maps:keys(Filter),
    Rows = [Row || Article <- maps:values(Articles), Row <- [summary(Article)],
        maps:with(Fields, Row) =:= Filter],
    Sorted = lists:sort(fun(A, B) -> before(A, B, Sort) end, Rows),
    {ok, #{data => lists:sublist(Sorted, Limit), meta => #{has_more => length(Rows) > Limit}}}.

-doc """
Lists articles from the request's collection with the options and result
of `list/2`. The listing uses the same snapshot as pages and assets.
An unknown engine raises `{unknown_renderer, Engine}`.

    {ok, #{data := Posts}} = zev_content:list(Ctx, posts, #{limit => 10}).
""".
-spec list(zev_http:context(), atom(), options()) -> {ok, listing()}.
list(Ctx, Engine, Options) -> list(snapshot(Ctx, Engine), Options).

snapshot(Ctx, Engine) ->
    {?MODULE, Loaded} = zev_view:renderer(Ctx, Engine),
    Loaded.

summary(#{template := Name, metadata := Meta}) ->
    Fields = maps:with([slug, title, description, date, published_at, tags, draft, url], Meta),
    Fields#{template => Name, metadata => Meta}.

check_sort([], _) -> ok;
check_sort([{Field, Direction} | Rest], Seen)
        when is_atom(Field), (Direction =:= asc orelse Direction =:= desc) ->
    zev_options:require(not lists:member(Field, Seen), content, sort, duplicate_field),
    check_sort(Rest, [Field | Seen]);
check_sort(_, _) -> zev_options:require(false, content, sort, invalid).

before(A, B, []) -> maps:get(slug, A) =< maps:get(slug, B);
before(A, B, [{Field, Direction} | Rest]) ->
    case {maps:find(Field, A), maps:find(Field, B)} of
        {X, Y} when X == Y -> before(A, B, Rest);
        {error, _} -> false;
        {_, error} -> true;
        {{ok, null}, _} -> false;
        {_, {ok, null}} -> true;
        {{ok, X}, {ok, Y}} when Direction =:= desc -> X > Y;
        {{ok, X}, {ok, Y}} -> X < Y
    end.

require_callback(Module, Function, Arity) ->
    case erlang:function_exported(Module, Function, Arity) of
        true -> ok;
        false -> error({missing_callback, Module, Function, Arity})
    end.
