%% Prepare files for the shell commands taught by the beginner guides.
-module(zev_docs_tutorial).
-export([prepare/3]).

prepare(Root, "worker", App) ->
    Path = filename:join(App, "src/fieldnotes.erl"),
    replace(Path, <<"-export([routes/0, config/0]).">>, <<"-export([routes/0, config/0, children/0]).">>),
    append(Path, sample(Root, "children"));
prepare(Root, "assets", App) ->
    [append(filename:join(App, Target), sample(Root, Name)) || {Name, Target} <-
        [{"assets_markup", "priv/views/home.mustache"}, {"assets_css", "priv/static/site.css"}]],
    copy_samples(Root, App, [{"assets_js", "priv/static/site.js"}]),
    Svg = sample(Root, "assets_svg"),
    {_, Rest} = xmerl_scan:string(unicode:characters_to_list(Svg), [{quiet, true}]),
    [] = string:trim(Rest),
    write(filename:join(App, "priv/static/images/notebook.svg"), Svg),
    replace(filename:join(App, "priv/views/layouts/site.mustache"), <<"</head>">>,
        [sample(Root, "assets_script_tag"), "</head>"]);
prepare(Root, "components", App) ->
    copy_samples(Root, App, [
        {"team_template", "priv/views/team.mustache"},
        {"member_card", "priv/views/components/member_card.mustache"},
        {"member_badge", "priv/views/components/member_badge.mustache"},
        {"featured_template", "priv/views/featured.mustache"},
        {"team_state", "src/fieldnotes_site.erl"},
        {"site_header", "priv/views/components/site_header.mustache"},
        {"site_footer", "priv/views/components/site_footer.mustache"},
        {"focused_layout", "src/fieldnotes_focused_layout.erl"},
        {"focused_template", "priv/views/layouts/focused.mustache"}]),
    [_, DefaultConfig] = binary:split(read(filename:join(Root,
        "apps/zev_cli/priv/templates/app.erl.tpl")), <<"config() ->">>),
    ConfigAnchor = binary:replace(<<"config() ->", DefaultConfig/binary>>,
        <<"@@APP@@">>, <<"fieldnotes">>, [global]),
    replace(filename:join(App, "src/fieldnotes.erl"), string:trim(ConfigAnchor),
        string:trim(sample(Root, "team_config"))),
    Layout = filename:join(App, "priv/views/layouts/site.mustache"),
    Bytes = read(Layout),
    {match, [[{Start, Length}]]} = re:run(Bytes, <<"<body>.*?</body>">>,
        [global, dotall, {capture, first, index}]),
    write(Layout, [binary:part(Bytes, 0, Start), string:trim(sample(Root, "layout_body")),
        binary:part(Bytes, Start + Length, byte_size(Bytes) - Start - Length)]),
    [begin
        Module = "fieldnotes_" ++ Name ++ "_page",
        write(filename:join(App, "test/" ++ Module ++ ".erl"),
            ["-module(", Module, ").\n-export([get/1, render/1]).\n"
             "get(Ctx) -> fieldnotes_team_page:get(Ctx).\n\n", sample(Root, Snippet)])
    end || {Name, Snippet} <- [{"focused", "team_focused_render"}, {"bare", "team_no_layout_render"}]],
    ok;
prepare(Root, "minimal", App) ->
    [Section, _] = binary:split(read(filename:join(Root, "README.md")), ~"\n## Try it\n", [global]),
    {match, [[~"erlang", Source], [~"mustache", Home], [~"mustache", Hello]]} =
        re:run(Section, ~B"```([^\n]+)\n(.*?)```", [global, dotall, {capture, [1, 2], binary}]),
    write(filename:join(App, "src/garden.erl"), Source),
    write(filename:join(App, "priv/views/home.mustache"), Home),
    write(filename:join(App, "priv/views/hello.mustache"), Hello);
prepare(_, Step, _) -> error({unknown_tutorial_step, Step}).

sample(Root, Name) -> read(filename:join(Root, "docs/site/priv/docs/snippets/" ++ Name ++ ".txt")).
copy_samples(Root, App, Samples) ->
    [write(filename:join(App, Target), sample(Root, Name)) || {Name, Target} <- Samples], ok.
read(Path) -> {ok, Bytes} = file:read_file(Path), Bytes.
write(Path, Bytes) -> ok = filelib:ensure_dir(Path), ok = file:write_file(Path, Bytes).
append(Path, Bytes) -> write(Path, [read(Path), "\n", Bytes]).
replace(Path, Anchor, Replacement) ->
    [Before, After] = binary:split(read(Path), Anchor, [global]),
    write(Path, [Before, Replacement, After]).
