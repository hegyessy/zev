-module(zev_live_delta_tests).
-include_lib("eunit/include/eunit.hrl").

compact_edit_roundtrip_test() ->
    Padding = binary:copy(~"é🐺abcdef", 100),
    Pairs = [{<<Padding/binary, "old", Padding/binary>>, <<Padding/binary, "new", Padding/binary>>},
        {Padding, <<Padding/binary, "added">>}, {<<"removed", Padding/binary>>, Padding},
        {Padding, <<>>}, {<<>>, Padding}, {~"x", ~"y"}],
    lists:foreach(fun({Old, New}) ->
        #{~"main" := #{instance := 1, ack := 2} = Change} =
            zev_live_delta:regions(#{~"main" => view(New, 2)}, #{~"main" => view(Old, 1)}, 7),
        ?assertEqual(New, apply_change(Old, Change)),
        ?assert(iolist_size(json:encode(Change)) =< iolist_size(json:encode(view(New, 2))))
    end, Pairs).

unicode_boundaries_test() ->
    %% é and è share a leading byte. é and ĩ share a trailing byte.
    %% The longer pairs exercise both splits within the same edit.
    Edits = [<<>>, ~"a", ~"é", ~"è", ~"ĩ", ~"京", ~"€", ~"🦊", ~"🦋",
        ~"é京", ~"è€", ~"🦊é", ~"🦋ĩ", ~"a\n\"a"],
    Padding = [<<>>, binary:copy(~"é🐺abc", 12)],
    [begin
        Old = <<Left/binary, A/binary, Right/binary>>,
        New = <<Left/binary, B/binary, Right/binary>>,
        ?assertEqual(reference(Old, New),
            zev_live_delta:regions(#{main => view(New, 2)}, #{main => view(Old, 1)}, 7))
    end || Left <- Padding, Right <- Padding, A <- Edits, B <- Edits, A =/= B].

escaped_size_boundary_test() ->
    %% Sweep across the full versus splice threshold with plain and escaped
    %% padding. Quotes, control bytes and newlines can change the winner.
    [begin
        Left = binary:copy(Pad, N div 2),
        Right = binary:copy(Pad, N - N div 2),
        Old = <<Left/binary, "old", Right/binary>>,
        New = <<Left/binary, "new", 0, 10, $", $\\, Right/binary>>,
        ?assertEqual(reference(Old, New),
            zev_live_delta:regions(#{main => view(New, 2)}, #{main => view(Old, 1)}, 7))
    end || Pad <- [~"a", ~"\"", ~"\n", <<0>>, ~"🌊"], N <- lists:seq(0, 64)].

%% Compare the exact wire choice with the original code-point algorithm.
reference(Old, New) ->
    {Prefix, OldRest, NewRest} = common(unicode:characters_to_list(Old),
        unicode:characters_to_list(New), 0),
    {Suffix, _, Reversed} = common(lists:reverse(OldRest), lists:reverse(NewRest), 0),
    Delta = #{base => 7, prefix => Prefix, suffix => Suffix,
        insert => unicode:characters_to_binary(lists:reverse(Reversed))},
    case iolist_size(json:encode(Delta)) < iolist_size(json:encode(#{html => New})) of
        true -> #{main => Delta#{instance => 1, ack => 2}};
        false -> #{main => view(New, 2)}
    end.

common([C | A], [C | B], N) -> common(A, B, N + 1);
common(A, B, N) -> {N, A, B}.

large_region_heap_test() ->
    %% Expanding either 200 KB region into a list would take over 400,000 words.
    N = 100 * 1024,
    Side = binary:copy(~"a", N),
    Old = view(<<Side/binary, "x", Side/binary>>, 1),
    New = view(<<Side/binary, "y", Side/binary>>, 2),
    {Pid, Ref} = spawn_opt(fun() ->
        #{main := #{prefix := N, suffix := N, insert := ~"y"}} =
            zev_live_delta:regions(#{main => New}, #{main => Old}, 7)
    end, [monitor, {max_heap_size, #{size => 65536, kill => true, error_logger => false}}]),
    receive {'DOWN', Ref, process, Pid, Reason} -> ?assertEqual(normal, Reason) end.

initial_and_unchanged_regions_test() ->
    Current = #{~"a" => view(~"one", 0), ~"b" => #{instance => 1, pending => true, ack => 0}},
    ?assertEqual(Current, zev_live_delta:regions(Current, #{}, 0)),
    ?assertEqual(#{}, zev_live_delta:regions(Current, Current, 1)),
    Ready = view(~"two", 0),
    ?assertEqual(#{~"b" => Ready}, zev_live_delta:regions(Current#{~"b" => Ready}, Current, 2)).

acknowledgements_and_replacements_test() ->
    Text = binary:copy(~"🐺", 100),
    Current = #{~"a" => view(Text, 1)},
    ?assertEqual(#{~"a" => #{instance => 1, ack => 2}},
        zev_live_delta:regions(#{~"a" => view(Text, 2)}, Current, 3)),
    lists:foreach(fun(View) ->
        Next = #{~"a" => View},
        ?assertEqual(Next, zev_live_delta:regions(Next, Current, 3))
    end, [(view(Text, 0))#{instance => 2}, #{instance => 1, ended => true, ack => 1},
        #{instance => 2, pending => true, ack => 0}, #{instance => 1, failed => true, ack => 1}]).

view(Html, Ack) -> #{instance => 1, html => Html, ack => Ack}.

apply_change(_, #{html := Html}) -> Html;
apply_change(Old, #{base := 7, prefix := Prefix, suffix := Suffix, insert := Insert}) ->
    Chars = unicode:characters_to_list(Old),
    unicode:characters_to_binary([lists:sublist(Chars, Prefix),
        unicode:characters_to_list(Insert), lists:nthtail(length(Chars) - Suffix, Chars)]).
