%% Generators read only the functions they edit. The rest of an application
%% module may use macros and conditional compilation.
-module(zev_cli_scaffold_tests).
-include_lib("eunit/include/eunit.hrl").

-define(APP, "src/cli_example.erl").

page_is_added_beside_macros_and_conditionals_test() -> with_project(fun(Root) ->
    Original = read(Root, ?APP),
    Before = snapshot(Root),
    Args = ["generate", "page", "about", "--path", "/about"],
    ?assertEqual(0, zev(Root, Args ++ ["--dry-run"])),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(0, zev(Root, Args)),
    %% The inserted route is the only difference, byte for byte.
    Expected = binary:replace(Original, ~"    [\n",
        ~"    [\n        {get, <<\"/about\">>, zev_view:page(cli_example_about_page)},\n"),
    ?assertNotEqual(Original, Expected),
    ?assertEqual(Expected, read(Root, ?APP)),
    assert_compiles(Root),
    ?assert(filelib:is_file(filename:join(Root, "src/cli_example_about_page.erl")))
end).

route_is_added_beside_macros_and_conditionals_test() -> with_project(fun(Root) ->
    Original = read(Root, ?APP),
    ?assertEqual(0, zev(Root, ["g", "route", "ping", "--path", "/ping", "--method", "post"])),
    Expected = binary:replace(Original, ~"    [\n",
        ~"    [\n        {post, <<\"/ping\">>, fun cli_example_ping_handler:handle/1},\n"),
    ?assertEqual(Expected, read(Root, ?APP)),
    assert_compiles(Root)
end).

add_sessions_beside_macros_and_conditionals_test() -> with_project(fun(Root) ->
    Original = read(Root, ?APP),
    Before = snapshot(Root),
    ?assertEqual(0, zev(Root, ["add", "sessions", "--dry-run"])),
    ?assertEqual(Before, snapshot(Root)),
    ?assertEqual(0, zev(Root, ["add", "sessions"])),
    Expected = binary:replace(Original, ~"#{ip => Ip,",
        ~"#{sessions => #{store => memory, origin => development}, ip => Ip,"),
    ?assertNotEqual(Original, Expected),
    ?assertEqual(Expected, read(Root, ?APP)),
    assert_compiles(Root)
end).

add_live_beside_macros_and_conditionals_test() -> with_project(fun(Root) ->
    Original = read(Root, ?APP),
    ?assertEqual(0, zev(Root, ["add", "live"])),
    Updated = read(Root, ?APP),
    assert_only_insertions(Original, Updated),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"static => #{include => [fun zev_live:assets/0]}")),
    ?assertNotEqual(nomatch, binary:match(Updated, ~"sessions => #{store => memory")),
    assert_compiles(Root)
end).

generators_run_beside_macros_and_conditionals_test() ->
    Cases = [
        {["g", "live", "greeting", "--path", "/greeting"],
            ~"++ zev_live:components(cli_example_greeting_live"},
        {["g", "blog", "posts", "--path", "/journal"], ~"content => #{posts => "},
        %% Automatic setup also wires database/0 and children/0 into the module.
        {["g", "resource", "todo", "title:text", "--path", "/todos"],
            ~"database() -> {zev_store, cli_example_db:options()}."},
        {["g", "resource", "todo", "title:text", "--path", "/todos", "--manual-setup"],
            ~"fun cli_example_db:assign/2], cli_example_todo_page:routes())"}
    ],
    [with_project(fun(Root) ->
        Original = read(Root, ?APP),
        Before = snapshot(Root),
        ?assertEqual(0, zev(Root, Args ++ ["--dry-run"])),
        ?assertEqual(Before, snapshot(Root)),
        ?assertEqual(0, zev(Root, Args)),
        Updated = read(Root, ?APP),
        assert_only_insertions(Original, Updated),
        ?assertNotEqual(nomatch, binary:match(Updated, Added)),
        assert_compiles(Root)
    end) || {Args, Added} <- Cases].

%% A second generator reads the modules an earlier one created.
generated_modules_may_use_macros_outside_their_declarations_test() -> with_project(fun(Root) ->
    ?assertEqual(0, zev(Root, ["g", "resource", "todo", "title:text", "--path", "/todos"])),
    Logged = ~"\n-include_lib(\"kernel/include/logger.hrl\").\nnote() -> ?LOG_INFO(\"in ~s\", [?MODULE]).\n",
    [ok = file:write_file(filename:join(Root, Path), Logged, [append]) ||
        Path <- ["src/cli_example_todo_page.erl", "src/cli_example_todo_paths.erl", "src/cli_example_db.erl"]],
    ?assertEqual(0, zev(Root, ["g", "page", "about"])),
    ?assertEqual(1, zev(Root, ["g", "page", "other", "--path", "/todos/:name"])),
    ?assertEqual(0, zev(Root, ["g", "resource", "book", "title:text", "--path", "/books"])),
    ?assertNotEqual(nomatch, binary:match(read(Root, "src/cli_example_db.erl"), ~"cli_example_book"))
end).

macro_in_the_route_list_is_named_test() ->
    Cases = [
        {~"{get, <<\"/\">>,", ~"{get, ?HOME_PATH,", ~"?HOME_PATH"},
        {~"zev_view:page(cli_example_home_page)}", ~"fun ?MODULE:home/1}", ~"?MODULE"},
        {~"    [\n", ~"    [\n        ?SHARED_ROUTES,\n", ~"?SHARED_ROUTES"},
        %% The whole function is read as written, not only its final list.
        {~"routes() ->\n", ~"routes() ->\n    ?LOG_INFO(\"routes\", []),\n", ~"?LOG_INFO"}
    ],
    [with_project(fun(Root) ->
        Source = binary:replace(read(Root, ?APP), Old, New),
        ok = write(Root, ?APP, Source),
        Before = snapshot(Root),
        {Offset, _} = binary:match(Source, Macro),
        Where = lists:flatten(io_lib:format("routes/0 uses the macro ~s on line ~b",
            [Macro, line(Source, Offset)])),
        Messages = [refusal(fun() -> zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}) end),
            refusal(fun() -> zev_cli_generate:plan("route", bundle(), Root, "cli_example", "ping", #{path => "/ping"}) end),
            refusal(fun() -> zev_cli_generate:plan("live", bundle(), Root, "cli_example", "greeting", #{path => "/greeting"}) end),
            refusal(fun() -> zev_cli_generate:plan("blog", bundle(), Root, "cli_example", "posts", #{path => "/journal"}) end),
            refusal(fun() -> zev_cli_generate:plan("resource", bundle(), Root, "cli_example", "todo",
                #{fields => ["title:text"], path => "/todos"}) end)],
        [begin
            ?assertNotEqual(nomatch, string:find(Message, Where)),
            ?assertNotEqual(nomatch, string:find(Message, "--no-route")),
            ?assertEqual(nomatch, string:find(Message, "Use a proper list of route tuples"))
        end || Message <- Messages],
        ?assertEqual(1, zev(Root, ["g", "page", "about", "--dry-run"])),
        ?assertEqual(1, zev(Root, ["g", "page", "about"])),
        ?assertEqual(Before, snapshot(Root)),
        %% Manual registration stays available and leaves the module alone.
        ?assertEqual(0, zev(Root, ["g", "page", "about", "--no-route"])),
        ?assertEqual(Source, read(Root, ?APP))
    end) || {Old, New, Macro} <- Cases].

conditional_routes_are_refused_test() ->
    Routes = ~"routes() ->\n    [\n        {get, <<\"/\">>, zev_view:page(cli_example_home_page)}\n    ].\n",
    Other = ~"routes() -> [].\n",
    Cases = [
        {[~"-ifdef(PUBLIC).\n", Routes, ~"-endif.\n"], "-ifdef"},
        {[~"-ifndef(PUBLIC).\n", Routes, ~"-else.\n", Other, ~"-endif.\n"], "-ifndef"},
        {[~"-ifdef(PUBLIC).\n", Other, ~"-else.\n", Routes, ~"-endif.\n"], "-ifdef"},
        {[~"-if(?OTP_RELEASE >= 28).\n", Routes, ~"-endif.\n"], "-if"},
        %% One definition in plain view does not settle which one is compiled.
        {[Routes, ~"-ifdef(PUBLIC).\n", Other, ~"-endif.\n"], "-ifdef"}
    ],
    [with_project(fun(Root) ->
        Source = binary:replace(read(Root, ?APP), Routes, iolist_to_binary(Block)),
        ok = write(Root, ?APP, Source),
        Before = snapshot(Root),
        {Block0, _} = binary:match(Source, iolist_to_binary(Block)),
        {Start, _} = binary:match(Source, list_to_binary(Directive ++ "("),
            [{scope, {Block0, byte_size(Source) - Block0}}]),
        Where = lists:flatten(io_lib:format("routes/0 is defined inside the ~s block that starts on line ~b",
            [Directive, line(Source, Start)])),
        Message = refusal(fun() -> zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}) end),
        ?assertNotEqual(nomatch, string:find(Message, Where)),
        ?assertNotEqual(nomatch, string:find(Message, "--no-route")),
        ?assertEqual(1, zev(Root, ["g", "page", "about"])),
        ?assertEqual(1, zev(Root, ["g", "resource", "todo", "title:text", "--path", "/todos", "--dry-run"])),
        ?assertEqual(Before, snapshot(Root))
    end) || {Block, Directive} <- Cases].

repeated_routes_are_refused_test() -> with_project(fun(Root) ->
    Source = <<(read(Root, ?APP))/binary, "\nroutes() -> [].\n">>,
    ok = write(Root, ?APP, Source),
    Message = refusal(fun() -> zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}) end),
    ?assertNotEqual(nomatch, string:find(Message, "routes/0 is defined more than once")),
    ?assertEqual(Source, read(Root, ?APP))
end).

unbalanced_conditionals_are_refused_test() ->
    [with_project(fun(Root) ->
        Source = <<(read(Root, ?APP))/binary, Extra/binary>>,
        ok = write(Root, ?APP, Source),
        Before = snapshot(Root),
        ?assertThrow({cli_error, _}, zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{})),
        ?assertEqual(1, zev(Root, ["add", "sessions"])),
        ?assertEqual(Before, snapshot(Root))
    end) || Extra <- [~"\n-endif.\n", ~"\n-else.\n", ~"\n-ifdef(TEST).\nextra() -> ok.\n"]].

%% A form that starts with a macro could define anything, so it matters only
%% to a function the generator cannot find.
macro_form_hides_only_missing_functions_test() -> with_project(fun(Root) ->
    Config = generated_config(),
    Original = <<(read(Root, ?APP))/binary, "\n?GENERATED_CALLBACKS.\n">>,
    ok = write(Root, ?APP, Original),
    ?assertEqual(0, zev(Root, ["g", "page", "about"])),
    Updated = read(Root, ?APP),
    assert_only_insertions(Original, Updated),
    Source = binary:replace(Updated, Config, <<>>),
    ?assertNotEqual(Updated, Source),
    ok = write(Root, ?APP, Source),
    Before = snapshot(Root),
    {Offset, _} = binary:match(Source, ~"?GENERATED_CALLBACKS"),
    Where = lists:flatten(io_lib:format(
        "line ~b cannot be read without the preprocessor and may define config/0", [line(Source, Offset)])),
    Project = #{root => Root, build_root => Root, app => "cli_example"},
    [?assertNotEqual(nomatch, string:find(refusal(Fun), Where)) || Fun <- [
        fun() -> zev_cli_scaffold:page(bundle(), Root, "cli_example", "contact", #{}) end,
        fun() -> zev_cli_optional:plan(Project, [sessions], []) end]],
    ?assertEqual(Before, snapshot(Root))
end).

%% Route generators read config/0 for content collections; setup edits it.
macro_or_conditional_config_is_named_test() ->
    Config = generated_config(),
    Cases = [
        {binary:replace(Config, ~"#{ip => Ip,", ~"#{name => ?SITE_NAME, ip => Ip,"), "config/0 uses the macro ?SITE_NAME on line "},
        {<<"-ifdef(TEST).\n", Config/binary, "-else.\nconfig() -> #{}.\n-endif.\n">>,
            "config/0 is defined inside the -ifdef block that starts on line "}
    ],
    [with_project(fun(Root) ->
        Source = binary:replace(read(Root, ?APP), Config, New),
        ?assertNotEqual(read(Root, ?APP), Source),
        ok = write(Root, ?APP, Source),
        Before = snapshot(Root),
        Project = #{root => Root, build_root => Root, app => "cli_example"},
        Messages = [refusal(fun() -> zev_cli_scaffold:page(bundle(), Root, "cli_example", "about", #{}) end),
            refusal(fun() -> zev_cli_optional:plan(Project, [sessions], []) end),
            refusal(fun() -> zev_cli_optional:plan(Project, [live], []) end),
            refusal(fun() -> zev_cli_generate:plan("blog", bundle(), Root, "cli_example", "posts", #{path => "/journal"}) end)],
        [?assertNotEqual(nomatch, string:find(Message, Where)) || Message <- Messages],
        ?assertEqual(1, zev(Root, ["add", "sessions"])),
        ?assertEqual(Before, snapshot(Root))
    end) || {New, Where} <- Cases].

%% Adding database/0 and children/0 must not collide with a hidden definition.
conditional_database_wiring_is_refused_test() -> with_project(fun(Root) ->
    Source = <<(read(Root, ?APP))/binary,
        "\n-ifdef(TEST).\ndatabase() -> {zev_store, test_db:options()}.\n-endif.\n">>,
    ok = write(Root, ?APP, Source),
    Before = snapshot(Root),
    Args = ["g", "resource", "todo", "title:text", "--path", "/todos"],
    ?assertEqual(1, zev(Root, Args)),
    ?assertEqual(Before, snapshot(Root))
end).

%% The fixture is the generated application module with the preprocessor
%% constructs a growing application collects around routes/0 and config/0.
fixture(Generated) ->
    Exported = binary:replace(Generated, ~"-export([routes/0, config/0]).\n",
        ~"""
        -export([routes/0, config/0, boot/0]).
        -include_lib("kernel/include/logger.hrl").
        -define(SITE_NAME, ~"Example").

        -ifdef(TEST).
        -export([site_name/0]).
        -endif.

        """),
    true = Exported =/= Generated,
    <<Exported/binary,
        (~"""

        boot() ->
            ?LOG_INFO("Starting ~s as ~s", [?MODULE, ?SITE_NAME]),
            ok.

        -ifdef(TEST).
        -include_lib("eunit/include/eunit.hrl").
        site_name() -> ?SITE_NAME.
        site_name_test() -> ?assertEqual(~"Example", site_name()).
        -else.
        -define(RELEASE_ONLY, true).
        -endif.

        """)/binary>>.

generated_config() ->
    ~"""
    config() ->
        {ok, Ip} = inet:parse_address(os:getenv("BIND_IP", "127.0.0.1")),
        #{ip => Ip, views => #{layout => ~"layouts/site"}}.

    """.

%% The edited module is still valid Erlang in both conditional branches.
assert_compiles(Root) ->
    File = filename:join(Root, ?APP),
    [?assertMatch({ok, cli_example, _, _}, compile:file(File, [binary, return | Defines])) ||
        Defines <- [[], [{d, 'TEST'}]]].

%% An edit made only of insertions leaves the original as a subsequence.
assert_only_insertions(Original, Updated) ->
    ?assertNotEqual(Original, Updated),
    ?assert(subsequence(Original, Updated)).
subsequence(<<>>, _) -> true;
subsequence(_, <<>>) -> false;
subsequence(<<Byte, Rest/binary>>, <<Byte, Updated/binary>>) -> subsequence(Rest, Updated);
subsequence(Original, <<_, Updated/binary>>) -> subsequence(Original, Updated).

refusal(Fun) ->
    try Fun() of
        _ -> error(expected_refusal)
    catch throw:{cli_error, Message} -> unicode:characters_to_list(Message)
    end.

line(Source, Offset) ->
    length(binary:matches(binary:part(Source, 0, Offset), ~"\n")) + 1.

%% Run the command as the launcher does, from inside the application.
zev(Root, Args) ->
    {ok, Cwd} = file:get_cwd(),
    ok = file:set_cwd(Root),
    try zev_cli:run(Args, bundle()) after ok = file:set_cwd(Cwd) end.

bundle() -> filename:dirname(code:priv_dir(zev_cli)).
read(Root, Path) -> zev_cli_files:read(filename:join(Root, Path)).
write(Root, Path, Data) -> file:write_file(filename:join(Root, Path), Data).
snapshot(Root) -> lists:sort(filelib:fold_files(Root, ".*", true,
    fun(Path, Acc) -> [{Path, file:read_file(Path)} | Acc] end, [])).
with_project(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-scaffold-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try
        {Root, Plan} = zev_cli_scaffold:new(bundle(), Dir, "cli_example"),
        ok = zev_cli_files:apply(Root, Plan, new, false),
        ok = write(Root, ?APP, fixture(read(Root, ?APP))),
        assert_compiles(Root),
        Fun(Root)
    after file:del_dir_r(Dir) end.
