-module(inbox_tests).
-moduledoc false.
-include_lib("eunit/include/eunit.hrl").

inbox_test_() -> {spawn, fun changes/0}.

changes() ->
    ok = inbox:start(),
    {ok, Mount} = inbox:mount(#{live => #{connected => false}}),
    ?assertMatch({_, _}, binary:match(iolist_to_binary(inbox:render(Mount)), ~"Internal 1")),
    #{version := 1, role := agent, rows := Initial} = inbox:command("read"),
    ?assertEqual(lists:seq(1, 120), ids(Initial)),
    #{version := 2, id := 121} = inbox:command("add"),
    #{version := 3} = inbox:command("update 91"),
    #{version := 4} = inbox:command("move 91"),
    #{rows := [#{id := 91, rev := 2, note := ~"Internal 91"}, #{id := 121} | _]} =
        inbox:command("read"),
    #{version := 5} = inbox:command("delete 91"),
    [?assertEqual(#{error => missing, version => 5}, inbox:command(Op ++ " 91"))
        || Op <- ["delete", "update", "move"]],
    #{version := 6} = inbox:command("reset"),
    #{rows := New} = inbox:command("read"),
    ?assertEqual(lists:seq(122, 241), ids(New)),
    #{version := 7} = inbox:command("downgrade"),
    #{role := customer, rows := Public} = inbox:command("read"),
    ?assertEqual([#{id => N, rev => 1} || N <- lists:seq(123, 241, 2)], Public),
    Html = iolist_to_binary(inbox:render(Mount)),
    ?assertMatch({_, _}, binary:match(Html, ~"Ticket 123")),
    ?assertEqual(nomatch, binary:match(Html, [~"Internal", ~"Ticket 122", ~"draft-"])),
    #{version := 8} = inbox:command("revoke"),
    ?assertEqual(~"", inbox:render(Mount)),
    ?assertEqual(#{error => forbidden, version => 8}, inbox:command("read")),
    ?assertEqual(#{error => forbidden, version => 8}, inbox:command("reset")).

ids(Rows) -> [N || #{id := N} <- Rows].
