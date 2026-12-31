-module(zev_release_metadata_tests).
-include_lib("eunit/include/eunit.hrl").

prepare_and_preserve_history_test_() ->
    checkout_test(fun(Root) ->
        Old = zev_release_metadata:check(Root),
        Version = zev_release_metadata:next_version(Old),
        Before = snapshot(Root),
        Changes = zev_release_metadata:plan(Root, Version),
        ?assert(map_size(Changes) > 20),
        ?assertEqual(Before, snapshot(Root)),
        ?assertEqual(Changes, zev_release_metadata:update(Root, Version)),
        ?assertEqual(Version, zev_release_metadata:check(Root)),
        {ok, [{tag, RecipeTag}]} = file:consult(filename:join(Root,
            "apps/zev_cli/priv/supabase/runtime-pin.term")),
        ?assertEqual(<<"v", Version/binary>>, list_to_binary(RecipeTag)),
        Availability = read(filename:join(Root, availability_path())),
        ?assertNotEqual(nomatch, binary:match(Availability, <<"v", Version/binary, "</code>">>)),
        [?assertEqual(nomatch, binary:match(Availability, Forbidden)) ||
            Forbidden <- [~"preview", ~"source", ~"commit", ~"awaiting release"]],
        ?assertEqual(#{}, zev_release_metadata:plan(Root, Version)),
        maps:foreach(fun(Path, Bytes) ->
            case protected(Path) of
                true -> ?assertEqual(Bytes, read(filename:join(Root, Path)));
                false -> ok
            end
        end, Before)
    end).

availability_drift_prevents_writes_test_() ->
    checkout_test(fun(Root) ->
        Version = zev_release_metadata:check(Root),
        Preview = read(filename:join(Root, availability_path())),
        Next = zev_release_metadata:next_version(Version),
        zev_release_metadata:update(Root, Next),
        Released = read(filename:join(Root, availability_path())),
        [begin
            ok = file:write_file(filename:join(Root, availability_path()), Bad),
            Before = snapshot(Root),
            ?assertException(error, {release_metadata, _}, zev_release_metadata:update(Root,
                zev_release_metadata:next_version(Next))),
            ?assertEqual(Before, snapshot(Root))
        end || Bad <- [Preview, <<Released/binary, Preview/binary>>,
            binary:replace(Released, Next, ~"0.0.0", [global])]]
    end).

source_recipe_keeps_reviewed_pin_until_version_changes_test_() ->
    checkout_test(fun(Root) ->
        Version = zev_release_metadata:next_version(zev_release_metadata:check(Root)),
        zev_release_metadata:update(Root, Version),
        Path = filename:join(Root, "apps/zev_cli/priv/supabase/runtime-pin.term"),
        Source = ~"{ref, \"85dc2ebff2652e64d638b7db6506a9b4af823550\"}.\n",
        ok = file:write_file(Path, Source),
        ?assertException(error, {release_metadata, _}, zev_release_metadata:check(Root)),
        Availability = ~"<p>These account features are awaiting release.</p>\n",
        ok = file:write_file(filename:join(Root, availability_path()), Availability),
        Version = zev_release_metadata:check(Root),
        ?assertEqual(#{}, zev_release_metadata:plan(Root, Version)),
        ?assertEqual(Availability, read(filename:join(Root, availability_path()))),
        ?assertEqual(Source, read(Path)),
        ok = file:write_file(Path, ~"{ref, \"main\"}.\n"),
        Before = snapshot(Root),
        ?assertException(error, {release_metadata, _},
            zev_release_metadata:update(Root, zev_release_metadata:next_version(Version))),
        ?assertEqual(Before, snapshot(Root))
    end).

drift_prevents_writes_test_() ->
    checkout_test(fun(Root) ->
        Path = filename:join(Root, "apps/zev_cli/priv/templates/rebar.config.tpl"),
        Version = zev_release_metadata:current_version(Root),
        ok = file:write_file(Path, binary:replace(read(Path), Version, <<"0.0.0">>, [global])),
        Before = snapshot(Root),
        ?assertException(error, {release_metadata, _}, zev_release_metadata:update(Root, <<"0.2.0">>)),
        ?assertEqual(Before, snapshot(Root)),
        try zev_release_metadata:check(Root)
        catch error:{release_metadata, Message} ->
            ?assertNotEqual(nomatch, binary:match(Message, <<"rebar.config.tpl: expected">>))
        end
    end).

required_field_test_() ->
    checkout_test(fun(Root) ->
        ok = file:write_file(filename:join(Root, "apps/zev_cli/src/zev_cli.erl"), <<"no version field">>),
        try zev_release_metadata:check(Root) of
            _ -> error(unexpected_success)
        catch error:{release_metadata, Message} ->
            ?assertNotEqual(nomatch, binary:match(Message, <<"zev_cli.erl: release field is missing">>))
        end
    end).

multiple_fields_preserve_bytes_test_() ->
    checkout_test(fun(Root) ->
        Version = zev_release_metadata:check(Root),
        Path = filename:join(Root, "README.md"),
        Source = iolist_to_binary(["\r\n", unicode:characters_to_binary("Café "),
            "{tag, \"v", Version, "\"} github.com/hegyessy/zev/blob/v", Version,
            "/file <code>v", Version, "</code> is the release to use\r\n"]),
        ok = file:write_file(Path, Source),
        Next = <<"1.0.0">>,
        Changes = zev_release_metadata:plan(Root, Next),
        ?assertEqual(binary:replace(Source, Version, Next, [global]), maps:get(Path, Changes))
    end).

invalid_versions_test_() ->
    [{binary_to_list(Version), fun() ->
        ?assertException(error, {release_metadata, _}, zev_release_metadata:plan("unused", Version))
    end} || Version <- [<<"v0.2.0">>, <<"0.2">>, <<"../escape">>, <<"0.2.0\n">>, <<"01.2.0">>]].

disposable_successor_test() ->
    ?assertEqual(<<"0.1.0-alpha.10">>, zev_release_metadata:next_version(<<"0.1.0-alpha.9">>)),
    ?assertEqual(<<"0.1.1">>, zev_release_metadata:next_version(<<"0.1.0">>)),
    ?assertEqual(<<"0.1.0-beta.1">>, zev_release_metadata:next_version(<<"0.1.0-beta">>)).

standalone_tags_test() ->
    Source = <<"{tag, \"v0.1.0-alpha.7\"}, {tag,\"v0.1.0-alpha.8\"}\n">>,
    ?assertEqual(#{versions => [<<"0.1.0-alpha.7">>, <<"0.1.0-alpha.8">>],
        source => <<"{tag, \"v1.0.0\"}, {tag,\"v1.0.0\"}\n">>},
        zev_release_metadata:tags(Source, <<"1.0.0">>)),
    ?assertEqual(#{versions => [], source => <<"unchanged">>},
        zev_release_metadata:tags(<<"unchanged">>, <<"1.0.0">>)).

checkout_test(Fun) -> {timeout, 30, fun() -> fixture(Fun) end}.

fixture(Fun) ->
    {ok, Cwd} = file:get_cwd(),
    Checkout = filename:dirname(Cwd),
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Base, "zev release metadata " ++ os:getpid() ++ " " ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    try
        [copy(filename:join(Checkout, Name), filename:join(Root, Name)) ||
            Name <- ["apps", "docs", "examples", "tools", "README.md", "CHANGELOG.md", "rebar.lock"]],
        Fun(Root)
    after ok = file:del_dir_r(Root) end.

copy(Source, Target) ->
    case filelib:is_dir(Source) of
        true ->
            ok = filelib:ensure_dir(filename:join(Target, "placeholder")),
            {ok, Names} = file:list_dir(Source),
            [copy(filename:join(Source, N), filename:join(Target, N)) || N <- Names,
                not lists:member(N, ["_build", ".rebar3", "__pycache__", "data"])], ok;
        false -> {ok, _} = file:copy(Source, Target), ok
    end.

snapshot(Root) ->
    filelib:fold_files(Root, ".*", true, fun(Path, Acc) ->
        Name = filename:join(lists:nthtail(length(filename:split(Root)), filename:split(Path))),
        Acc#{Name => read(Path)}
    end, #{}).

protected(Path) ->
    Parts = filename:split(Path),
    lists:member("history", Parts) orelse lists:prefix("history_", filename:basename(Path)) orelse
        lists:member(hd(Parts), ["examples", "tools"]) orelse lists:prefix(["docs", "releases"], Parts) orelse
        lists:member(filename:basename(Path), ["CHANGELOG.md", "rebar.lock"]).
read(Path) -> {ok, Bytes} = file:read_file(Path), Bytes.
availability_path() -> "docs/site/priv/views/supabase/availability.mustache".
