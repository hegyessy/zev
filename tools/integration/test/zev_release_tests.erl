%% Fast release decisions and file updates need no external services.
-module(zev_release_tests).
-include_lib("eunit/include/eunit.hrl").

semver_test() ->
    Versions = [<<"0.1.0-alpha.9">>, <<"0.1.0-alpha.10">>, <<"0.1.0-beta">>, <<"0.1.0-rc.1">>, <<"0.1.0">>, <<"0.2.0">>],
    ?assertEqual(Versions, [V || {_,V} <- lists:sort([{zev_release_files:version_key(V), V} || V <- lists:reverse(Versions)])]),
    [rejects(fun() -> zev_release_files:version_key(V) end) || V <-
        [<<"v0.1.0">>, <<"../bad">>, <<"0.1.0-alpha.01">>, <<"01.2.3">>, <<"0.1.0\n">>]].

version_policy_test() ->
    [begin ?assertEqual(Expected, zev_release_files:next_version(Current, Kind)) end ||
        {Current, Kind, Expected} <- [
            {<<"0.1.0-alpha.9">>, internal, <<"0.1.0">>},
            {<<"0.1.0-rc.1">>, breaking, <<"0.1.0">>},
            {<<"0.1.3">>, fix, <<"0.1.4">>},
            {<<"0.1.3">>, feature, <<"0.2.0">>},
            {<<"0.1.3">>, breaking, <<"0.2.0">>},
            {<<"0.99.8">>, breaking, <<"0.100.0">>},
            {<<"1.2.3">>, fix, <<"1.2.4">>},
            {<<"1.2.3">>, feature, <<"1.3.0">>},
            {<<"1.2.3">>, breaking, <<"2.0.0">>}]],
    rejects(fun() -> zev_release_files:next_version(<<"0.2.0">>, internal) end).

release_labels_test() ->
    [begin ?assertEqual(Kind, zev_release_files:impact(labelled(42, [Label, <<"documentation">>]))) end ||
        {Label, Kind} <- [{<<"release:fix">>, fix}, {<<"release:feature">>, feature},
            {<<"release:breaking">>, breaking}, {<<"release:internal">>, internal}]],
    [rejects(fun() -> zev_release_files:impact(labelled(42, Labels)) end) ||
        Labels <- [[], [<<"documentation">>], [<<"release:patch">>],
            [<<"release:fix">>, <<"release:breaking">>]]].

labelled(N, Labels) -> #{<<"number">> => N,
    <<"labels">> => [#{<<"name">> => Name} || Name <- Labels]}.

rejected_pr_test() ->
    [begin C = #{api => fun(_, _) -> PR end, checkout => fun(_, _, _) -> error(unexpected_checkout) end},
        rejects(fun() -> zev_release:release_checkout(C, 1, fun(_, _, _) -> error(unexpected_candidate) end) end)
    end || PR <- [#{<<"merged">> => false}, #{<<"merged">> => true, <<"base">> => #{<<"ref">> => <<"main">>},
        <<"head">> => #{<<"repo">> => #{<<"full_name">> => <<"other/repo">>}}}]].

prepare_retry_test() ->
    PR = #{<<"head">> => #{<<"ref">> => <<"release/v0.2.0">>,
        <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}}, <<"html_url">> => <<"existing">>},
    C = #{api => fun(_, _) -> [PR] end,
        checkout => fun(_, _, _) -> error(unexpected_checkout) end},
    [zev_release:prepare(C, V) || V <- [<<"0.2.0">>, <<>>, <<"auto">>]],
    rejects(fun() -> zev_release:prepare(C, <<"0.3.0">>) end),
    rejects(fun() -> zev_release:prepare(C#{api => fun(_, _) -> [PR, PR] end}, <<>>) end).

open_release_pagination_test() ->
    PR = #{<<"head">> => #{<<"ref">> => <<"release/v0.2.0">>,
        <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}}, <<"html_url">> => <<"existing">>},
    Ordinary = PR#{<<"head">> => #{<<"ref">> => <<"feature">>,
        <<"repo">> => #{<<"full_name">> => <<"hegyessy/zev">>}}},
    C = #{api => fun(E, _) -> case string:find(E, "page=2") of
        nomatch -> lists:duplicate(100, Ordinary); _ -> [PR] end end,
        checkout => fun(_, _, _) -> error(unexpected_checkout) end},
    zev_release:prepare(C, <<>>).

formula_test() -> zev_tool_files:temporary(fun(Root) ->
    Formula = filename:join(Root, "Formula/zev.rb"), README = filename:join(Root, "README.md"),
    ok = zev_tool_files:write(Formula, <<"class Zev < Formula\n  url \"ssh://git@github.com/hegyessy/zev.git\",\n      tag: \"v0.1.0-alpha.9\",\n      revision: \"old\"\n  version \"0.1.0-alpha.9\"\n  depends_on \"erlang\"\nend\n">>),
    ok = file:write_file(README, <<"guides for 0.1.0-alpha.9\n[0.1.0-alpha.9 release notes](https://github.com/hegyessy/zev/blob/v0.1.0-alpha.9/docs/releases/v0.1.0-alpha.9.md)\n">>),
    V = <<"0.1.0-alpha.10">>, Sha = b(lists:duplicate(40, $a)),
    zev_release_files:formula(Root, V, Sha), Before = {read(Formula), read(README)},
    zev_release_files:formula(Root, V, Sha), ?assertEqual(Before, {read(Formula), read(README)}),
    ?assert(binary:match(read(Formula), <<"depends_on \"erlang\"">>) =/= nomatch),
    ?assertEqual(nomatch, binary:match(read(README), <<"alpha.9">>)),
    rejects(fun() -> zev_release_files:formula(Root, <<"0.1.0-alpha.9">>, Sha) end),
    ?assertEqual(Before, {read(Formula), read(README)})
end).

readonly_doctor_test() ->
    C = #{api => fun(E, _) -> case lists:member(E, ["repos/hegyessy/zev", "repos/hegyessy/homebrew-tap", "repos/hegyessy/zev-registry"]) of
        true -> #{<<"default_branch">> => <<"main">>}; false -> ?assert(string:find(E, "per_page=1") =/= nomatch), #{} end end,
        command => fun(["escript", Script], _, _) -> ?assertEqual("test_release_automation", filename:basename(Script)), success() end,
        packages => fun(check, _, _) -> ok end},
    zev_release:doctor(C, "/unused").

api_errors_test() ->
    Endpoint = "repos/test/repo/releases/tags/v0.2.0",
    C = fun(Status, Out, Err) -> #{command => fun(["gh", "api", E], _, _) ->
        ?assertEqual(Endpoint, E), #{status => Status, stdout => Out, stderr => Err, output => <<Out/binary, Err/binary>>}
    end} end,
    NotFound = C(1, <<>>, <<"gh: Not Found (HTTP 404)">>),
    ?assertEqual(undefined, zev_release:api(NotFound, Endpoint, true)),
    rejects(fun() -> zev_release:api(NotFound, Endpoint, false) end),
    rejects(fun() -> zev_release:api(C(1, <<>>, <<"HTTP 401">>), Endpoint, true) end),
    ?assertEqual(#{<<"id">> => 1}, zev_release:api(C(0, <<"{\"id\":1}">>, <<>>), Endpoint, false)).

read(P) -> zev_tool_files:read(P).
b(S) -> unicode:characters_to_binary(S).
success() -> #{status => 0, stdout => <<>>, stderr => <<>>, output => <<>>}.
rejects(Fun) -> try Fun(), error(expected_rejection) catch error:{release, _} -> ok end.
