%% Tailwind setup uses the same transactional file plan as other generators.
-module(zev_cli_tailwind).
-moduledoc false.
-compile(warn_missing_doc).
-export([new/2, add/3, add/4]).

new(Bundle, Plan) ->
    [case Op of
        {create, ".gitignore", Data, Mode} -> {create, ".gitignore", [Data, ignore()], Mode};
        {create, "priv/views/layouts/site.mustache", Data, Mode} ->
            {create, "priv/views/layouts/site.mustache", stylesheet_link(Data, checked), Mode};
        {create, "priv/static/site.css", _, Mode} ->
            {create, "priv/static/site.css", zev_cli_scaffold:template(Bundle, "site-tailwind.css.tpl", []), Mode};
        _ -> Op
    end || Op <- Plan] ++ files(Bundle, true) ++ [hook(Bundle, "bin/tailwind")].

add(Bundle, Root, BuildRoot) -> add(Bundle, Root, BuildRoot, false).

add(Bundle, Root, BuildRoot, Preflight) ->
    Layout = "priv/views/layouts/site.mustache",
    OldLayout = zev_cli_files:read(filename:join(Root, Layout)),
    Gitignore = filename:join(Root, ".gitignore"),
    IgnorePlan = case file:read_file(Gitignore) of
        {ok, Old} -> [{replace, ".gitignore", Old, [Old, "\n", ignore()]}];
        {error, enoent} -> [zev_cli_scaffold:create(".gitignore", ignore())];
        {error, _} -> fail("Cannot read .gitignore.")
    end,
    %% A shared build owns its hook at the build root. Return a build-root plan
    %% with all application file paths rebased into it.
    Prefix = lists:nthtail(length(filename:split(BuildRoot)), filename:split(Root)),
    AppPlan = files(Bundle, Preflight) ++ IgnorePlan ++
        [{replace, Layout, OldLayout, stylesheet_link(OldLayout, compatible)}],
    [{Action, filename:join(Prefix ++ [Path]), A, B} || {Action, Path, A, B} <- AppPlan] ++
        [hook(Bundle, filename:join(Prefix ++ ["bin/tailwind"]))].

files(Bundle, Preflight) ->
    CSS = case Preflight of true -> "tailwind-preflight.css.tpl"; false -> "tailwind.css.tpl" end,
    Plan = [zev_cli_scaffold:create(Path, zev_cli_scaffold:template(Bundle, Template, [])) ||
        {Path, Template} <- [{"assets/tailwind.css", CSS},
            {"tailwind.config", "tailwind.config.tpl"}]],
    Tool = zev_cli_scaffold:template(Bundle, "tailwind.escript.tpl", []),
    Plan ++ [{create, "bin/tailwind", Tool, 8#755}].

hook(Bundle, Relative) ->
    %% Rebar hook commands are shell strings. Quote even ordinary paths, including
    %% spaces, apostrophes, dollar signs and backticks; arguments never interpolate.
    Shell = "'" ++ string:replace(Relative, "'", "'\\''", all) ++ "'",
    Escaped = lists:flatten(io_lib:format("~tp", [lists:flatten(Shell)])),
    %% The template supplies its own surrounding string, so use its Erlang content.
    Data = zev_cli_scaffold:template(Bundle, "tailwind.config.script.tpl",
        [{"TAILWIND_SCRIPT", lists:sublist(Escaped, 2, length(Escaped) - 2)}]),
    zev_cli_scaffold:create("rebar.config.script", Data).
ignore() -> "/priv/static/built/tailwind.css\n/_build/tailwind/\n".
stylesheet_link(Data0, Mode) ->
    Raw = iolist_to_binary(Data0),
    %% Load existing handwritten CSS inside Tailwind's component layer so utilities
    %% can override it. Keep the source file user-owned and publicly trackable.
    Legacy = binary:replace(Raw,
        <<"{{#assets.prefix}}<link rel=\"stylesheet\" href=\"{{assets.prefix}}/site.css\">{{/assets.prefix}}">>, <<>>),
    Data = binary:replace(Legacy,
        ~"{{#assets.prefix}}<link rel=\"stylesheet\" href=\"{{#asset}}site.css{{/asset}}\">{{/assets.prefix}}", <<>>),
    %% Updating the installed CLI does not update an existing app's libraries.
    Url = case Mode of
        checked -> ~"{{#asset}}built/tailwind.css{{/asset}}";
        compatible -> ~"{{assets.prefix}}/built/tailwind.css"
    end,
    case binary:matches(Data, <<"</head>">>) of
        [_] -> binary:replace(Data, <<"</head>">>,
            iolist_to_binary([~"  {{#assets.prefix}}<link rel=\"stylesheet\" href=\"", Url,
                ~"\">{{/assets.prefix}}\n</head>"]));
        _ -> fail("Tailwind setup needs one </head> in priv/views/layouts/site.mustache. Add the integration manually for custom layouts.")
    end.
fail(Message) -> throw({cli_error, Message}).
