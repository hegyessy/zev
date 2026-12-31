-module(zev_cli_blog_tests).
-include_lib("eunit/include/eunit.hrl").

commands_test() ->
    ?assertEqual({add_optional, content, #{dry_run => true}}, zev_cli:parse(["add", "content", "--dry-run"])),
    ?assertEqual({generate, "blog", "posts", #{path => "/journal", dry_run => true}},
        zev_cli:parse(["g", "blog", "posts", "--path", "/journal", "--dry-run"])),
    [?assertThrow({cli_error, _}, zev_cli:parse(Args)) || Args <- [
        ["g", "blog"], ["g", "blog", "posts", "--index", "/"],
        ["g", "blog", "posts", "--manual-setup"], ["g", "blog", "posts", "--no-route"]]].

content_install_test() -> with_project(fun(Root) ->
    Source = read(Root, "src/cli_example.erl"),
    Plan = optional(Root),
    Before = snapshot(Root),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(Source, read(Root, "src/cli_example.erl")),
    {ok, Config} = file:consult(filename:join(Root, "rebar.config")),
    Deps = proplists:get_value(deps, Config),
    {zev, Version} = lists:keyfind(zev, 1, Deps),
    {ok, [{application, cli_example, Props}]} = file:consult(filename:join(Root, "src/cli_example.app.src")),
    [begin
        ?assertEqual({Package, Version},
            lists:keyfind(Package, 1, Deps)),
        ?assert(lists:member(Package, proplists:get_value(applications, Props)))
    end || Package <- [zev_content, zev_markdown, zev_frontmatter]],
    [?assertNot(lists:keymember(Package, 1, Deps)) || Package <- [zev_store, zev_data]],
    ?assertNot(filelib:is_file(filename:join(Root, "config/sys.config"))),
    ?assertEqual([], optional(Root))
end).

blog_plan_test() -> with_project(fun(Root) ->
    Site = read(Root, "priv/views/layouts/site.mustache"),
    CSS = read(Root, "priv/static/site.css"),
    Original = read(Root, "src/cli_example.erl"),
    %% Existing app-owned state and another collection must survive insertion.
    Source = binary:replace(Original, ~"#{ip => Ip,", ~"#{data => #{adapter => custom}, content => #{notes => #{directory => ~\"priv/notes\", path => ~\"/notes/:entry\"}}, ip => Ip,"),
    ok = write(Root, "src/cli_example.erl", Source),
    {Plan, _} = blog(Root, #{path => "/journal"}),
    ?assertEqual(1, length([Op || Op = {replace, "src/cli_example.erl", _, _} <- Plan])),
    Before = snapshot(Root),
    ok = zev_cli_files:apply(Root, Plan, existing, true),
    ?assertEqual(Before, snapshot(Root)),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    ?assertEqual(Site, read(Root, "priv/views/layouts/site.mustache")),
    ?assertEqual(CSS, read(Root, "priv/static/site.css")),
    Config = app_config(Root),
    ?assertMatch(#{data := #{adapter := custom}, views := #{layout := ~"layouts/site"},
        content := #{notes := #{path := ~"/notes/:entry"}, posts := #{directory := ~"priv/content/posts",
            path := ~"/journal/:entry", index := cli_example_posts_blog_page, layout := ~"layouts/blog_posts",
            layouts := #{~"feature" := ~"layouts/blog_posts_feature"}}}}, Config),
    Updated = read(Root, "src/cli_example.erl"),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"{get, <<\"/\">>, zev_view:page(cli_example_home_page)}")),
    ?assertEqual(nomatch, binary:match(Updated, ~"{get, ~\"/journal\"")),
    [?assert(filelib:is_file(filename:join(Root, Path))) || Path <- [
        "priv/content/posts/welcome.md", "priv/content/posts/field-notes/index.md",
        "priv/content/posts/field-notes/feature.css", "test/cli_example_posts_blog_page_tests.erl"]],
    ?assertEqual([], optional(Root)),
    After = snapshot(Root),
    ?assertThrow({cli_error, _}, blog(Root, #{path => "/journal"})),
    ?assertEqual(After, snapshot(Root)),
    %% A changed generated file must never be overwritten by a pending plan.
    ok = write(Root, "priv/content/posts/welcome.md", ~"My writing"),
    ?assertThrow({cli_error, _}, zev_cli_files:apply(Root, Plan, existing, false)),
    ?assertEqual(~"My writing", read(Root, "priv/content/posts/welcome.md"))
end).

collection_routes_protected_test() -> with_project(fun(Root) ->
    {Plan, _} = blog(Root, #{path => "/journal"}),
    ok = zev_cli_files:apply(Root, Plan, existing, false),
    Before = snapshot(Root),
    [?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "shadow",
        #{path => Path})) || Path <- ["/journal", "/journal/:slug", "/journal/:slug/:file"]],
    ?assertThrow({cli_error, _}, zev_cli_scaffold:check_routes(Root, "cli_example",
        [{"GET", "/journal/:slug/", ~"unused"}])),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "record",
        #{path => "/journal", fields => ["title:text"]})),
    ?assertThrow({cli_error, _}, zev_cli_generate:plan("blog", bundle(), Root, "cli_example", "other",
        #{path => "/journal"})),
    ?assertEqual(Before, snapshot(Root)),
    {OtherPlan, _} = zev_cli_generate:plan("blog", bundle(), Root, "cli_example", "other", #{path => "/notes"}),
    ok = zev_cli_files:apply(Root, OtherPlan, existing, false),
    ?assertMatch(#{content := #{posts := #{path := ~"/journal/:entry"}, other := #{path := ~"/notes/:entry"}}}, app_config(Root))
end).

refusal_test() -> with_project(fun(Root) ->
    [?assertThrow({cli_error, _}, blog(Root, Opts)) || Opts <- [#{}, #{path => "/"}, #{path => "/:entry"}]],
    Original = read(Root, "src/cli_example.erl"),
    Cases = [
        binary:replace(Original, ~"views => #{layout", ~"views => #{engines => #{posts => {custom, #{}}}, layout"),
        binary:replace(Original, ~"views => #{layout", ~"views => #{engine => posts, layout"),
        binary:replace(Original, ~"views => #{layout => ~\"layouts/site\"}", ~"views => false"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => content_config(), ip => Ip,"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => #{posts => #{}}, ip => Ip,"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => #{other => #{path => ~\"/journal/:slug\"}}, ip => Ip,"),
        binary:replace(Original, ~"{get, <<\"/\">>", ~"{get, <<\"/journal\">>"),
        binary:replace(Original, ~"{get, <<\"/\">>", ~"{get, <<\"/journal/:slug\">>"),
        binary:replace(Original, ~"{get, <<\"/\">>", ~"{get, <<\"/journal/:slug/\">>"),
        binary:replace(Original, ~"{get, <<\"/\">>", ~"{get, <<\"/journal/:slug/:file\">>"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => #{other => #{path => ~\"/notes/:id/tail\"}}, ip => Ip,"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => #{other => #{path => ~\"/notes/:id/:entry\"}}, ip => Ip,"),
        binary:replace(Original, ~"#{ip => Ip,", ~"#{content => #{collection_alias() => #{path => ~\"/notes/:entry\"}}, ip => Ip,")],
    [begin
        ok = write(Root, "src/cli_example.erl", Source),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, blog(Root, #{path => "/journal"})),
        ?assertEqual(Before, snapshot(Root))
    end || Source <- Cases]
end).

blog(Root, Options) -> zev_cli_generate:plan("blog", bundle(), Root, "cli_example", "posts", Options).
optional(Root) ->
    {Files, []} = zev_cli_optional:plan(#{root => Root, build_root => Root, app => "cli_example"}, [content], []),
    Files.
bundle() -> filename:dirname(code:priv_dir(zev_cli)).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
write(Root, Path, Data) -> file:write_file(filename:join(Root, Path), Data).
snapshot(Root) -> lists:sort(filelib:fold_files(Root, ".*", true,
    fun(Path, Acc) -> [{Path, file:read_file(Path)} | Acc] end, [])).
app_config(Root) ->
    {ok, cli_example, Beam} = compile:file(filename:join(Root, "src/cli_example.erl"), [binary]),
    {module, cli_example} = code:load_binary(cli_example, "cli_example.erl", Beam),
    try cli_example:config()
    after code:purge(cli_example), code:delete(cli_example), code:purge(cli_example) end.
with_project(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-blog-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        Fun(Root)
    after file:del_dir_r(Dir) end.
