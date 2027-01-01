%% An opt-in application recipe. Planning reads bundled text and writes nothing.
-module(zev_cli_supabase).
-moduledoc false.
-compile(warn_missing_doc).
-export([new/4]).

new(Bundle, App, Options, Base) ->
    Mode = case maps:get(local_auth, Options, false) of true -> local; false -> supabase end,
    Pin = runtime_pin(Bundle),
    AppSource = "src/" ++ App ++ ".erl",
    AppManifest = "src/" ++ App ++ ".app.src",
    HomeTest = "test/" ++ App ++ "_home_page_tests.erl",
    Replaced = [case Op of
        {create, "rebar.config", Data, Permissions} ->
            {create, "rebar.config", rebar_config(Data, Mode, Pin, Options), Permissions};
        {create, ".gitignore", Data, Permissions} ->
            {create, ".gitignore", [Data, "/data/\n/secrets/\n"], Permissions};
        {create, "README.md", _, Permissions} ->
            {create, "README.md", readme(App, Mode, Pin), Permissions};
        {create, Path, Data, Permissions} ->
            case Path of
                AppSource ->
                    {create, Path, sample(Bundle, "supabase_app", App), Permissions};
                AppManifest ->
                    {create, Path, app_manifest(Data), Permissions};
                HomeTest ->
                    {create, Path, named_template(Bundle, "home_tests.erl.tpl", App), Permissions};
                _ -> Op
            end
    end || Op <- Base],
    Files = [{"supabase_config", "src/" ++ App ++ "_config.erl"},
        {"supabase_login", "src/" ++ App ++ "_login_page.erl"},
        {"supabase_accounts_page", "src/" ++ App ++ "_accounts_page.erl"},
        {"supabase_account_template", "priv/views/account.mustache"},
        {"supabase_todos", "src/" ++ App ++ "_todos.erl"},
        {"supabase_page", "src/" ++ App ++ "_todo_page.erl"},
        {"supabase_tests", "test/" ++ App ++ "_supabase_tests.erl"},
        {"supabase_login_template", "priv/views/login.mustache"},
        {"supabase_index", "priv/views/todo/index.mustache"},
        {"supabase_schema", "priv/migrations/001_private_todos.sql"},
        {case Mode of local -> "supabase_local_env"; supabase -> "supabase_env" end, ".env.example"}],
    Local = case Mode of
        supabase -> [];
        local -> [{"supabase_local_db", "src/" ++ App ++ "_db.erl"},
            {"supabase_local_accounts", "src/" ++ App ++ "_accounts.erl"},
            {"private_resource_password", "src/" ++ App ++ "_password.erl"}]
    end,
    Replaced ++ [zev_cli_scaffold:create(Path, sample(Bundle, Name, App)) || {Name, Path} <- Files ++ Local] ++
        [zev_cli_scaffold:create("priv/views/todo/" ++ Name ++ ".mustache",
            asset(Bundle, "todo_" ++ Name ++ ".mustache")) || Name <- ["new", "edit", "show"]] ++
        [zev_cli_scaffold:create("docs/supabase.md", named_template(Bundle, "README.md.tpl", App))].

runtime_pin(Bundle) ->
    [Pin] = terms(asset(Bundle, "runtime-pin.term")),
    case Pin of
        {ref, Ref} when is_list(Ref) ->
            case re:run(Ref, ~S"^[0-9a-f]{40}\z", [{capture, none}]) of
                match -> Pin;
                _ -> fail("The Supabase recipe needs a reviewed full commit pin.")
            end;
        {tag, Tag} when is_list(Tag) ->
            case zev_cli_deps:semver(Tag) of
                {ok, _} -> Pin;
                error -> fail("The Supabase recipe needs a release tag pin.")
            end;
        _ -> fail("The Supabase recipe needs an immutable dependency pin.")
    end.

rebar_config(Data, Mode, Pin, Options) ->
    Terms = terms(Data),
    %% Pin the complete selected framework closure. A reviewed source commit's
    %% own package configs may still refer to the previous published tag.
    Names = [zev, zev_cli, zev_dev, zev_supabase, zev_supabase_web, zev_env, zev_session, zev_session_mnesia, zev_csrf,
        zev_files, zev_http, zev_router, zev_view, zev_web, zev_mustache] ++
        case Mode of local -> [zev_sqlite, zev_store]; supabase -> [] end ++
        %% Source previews override the hook's release fallback. Released apps
        %% use that matching fallback alone, keeping one literal pin for upgrades.
        case {maps:get(tailwind, Options, false), Pin} of
            {true, {ref, _}} -> [zev_tailwind];
            _ -> []
        end,
    %% Releases are packages; an unreleased commit is only available from Git.
    Source = case Pin of {tag, _} -> registry; {ref, _} -> "git@github.com:hegyessy/zev.git" end,
    Dependencies = [zev_cli_deps:dependency(Name, Source, Pin) || Name <- Names],
    Updated = lists:keyreplace(deps, 1, Terms, {deps, Dependencies}),
    {relx, Release} = lists:keyfind(relx, 1, Updated),
    %% Include storage without starting Mnesia before the app selects its directory.
    Storage = [{mnesia, load}, {zev_session_mnesia, load}] ++
        case Mode of local -> [{zev_sqlite, load}]; supabase -> [] end,
    WithStorage = [case Term of
        {release, Identity, Applications} ->
            {release, Identity, Applications ++ Storage};
        _ -> Term
    end || Term <- Release],
    Final = lists:keyreplace(relx, 1, Updated, {relx, WithStorage}),
    document(Final).

app_manifest(Data) ->
    [{application, App, Properties}] = terms(Data),
    Applications = [kernel, stdlib, crypto, zev, zev_supabase, zev_supabase_web, zev_env, zev_session, zev_csrf],
    document([{application, App, lists:keyreplace(applications, 1, Properties,
        {applications, Applications})}]).

%% The application prefix changes; the SQL table is shared with the guide.
sample(Bundle, "supabase_schema", _) -> asset(Bundle, "supabase_schema.txt");
sample(Bundle, Name, App) ->
    Parts = binary:split(asset(Bundle, Name ++ ".txt"), ~"zev_tasknotes_todos", [global]),
    lists:join(~"zev_tasknotes_todos", [binary:replace(Part, ~"tasknotes",
        list_to_binary(App), [global]) || Part <- Parts]).

named_template(Bundle, Name, App) ->
    binary:replace(asset(Bundle, Name), ~"@@APP@@", list_to_binary(App), [global]).

readme(App, Mode, Pin) ->
    ["# ", App, "\n\nPrivate todos with Supabase and ",
        case Mode of supabase -> "Supabase Auth"; local -> "application-owned local accounts" end,
        ".\n\nFollow [docs/supabase.md](docs/supabase.md) before starting the server. ",
        "It explains provider SQL, accounts, private configuration, browser checks and releases.\n\n",
        "Run `bin/zev test` from this folder for the provider-free validation tests.\n\n",
        "Framework dependencies use ", pin_description(Pin), ".\n"].

pin_description({ref, Ref}) -> ["reviewed commit `", Ref, "`"];
pin_description({tag, Tag}) -> ["release `", Tag, "`"].

asset(Bundle, Name) -> zev_cli_files:read(filename:join([Bundle, "priv", "supabase", Name])).
document(Terms) -> [io_lib:format("~tp.~n", [Term]) || Term <- Terms].
terms(Data) ->
    {ok, Tokens, _} = erl_scan:string(unicode:characters_to_list(Data)),
    forms(Tokens, [], []).
forms([], [], Acc) -> lists:reverse(Acc);
forms([{dot, _} = Dot | Rest], Current, Acc) ->
    {ok, Term} = erl_parse:parse_term(lists:reverse([Dot | Current])),
    forms(Rest, [], [Term | Acc]);
forms([Token | Rest], Current, Acc) -> forms(Rest, [Token | Current], Acc).
fail(Message) -> throw({cli_error, Message}).
