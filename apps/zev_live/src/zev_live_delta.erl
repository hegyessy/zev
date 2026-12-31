%% Compare against the last snapshot sent on this stream, not an intermediate
%% worker render. Prefix/suffix lengths are Unicode code points.
-module(zev_live_delta).
-moduledoc false.
-compile(warn_missing_doc).
-export([regions/3, regions/4]).

-doc false.
regions(Current, Previous, Base) -> regions(Current, Previous, Base, false).

-doc false.
regions(Current, Previous, Base, Ranges) ->
    maps:fold(fun(Id, View, Acc) ->
        case maps:find(Id, Previous) of
            {ok, View} -> Acc;
            {ok, Old} -> Acc#{Id => diff(Old, View, Base, Ranges)};
            error -> Acc#{Id => maps:remove(row_index, View)}
        end
    end, #{}, Current).

%% A replacement or transition out of pending always sends full HTML.
%% Index entries are private even on the first frame and on remount.
diff(#{instance := N, html := Old} = Before, #{instance := N, html := New} = View, Base, Ranges) ->
    Metadata = maps:without([html, row_index], View),
    Edit = case Old =:= New of
        true -> #{};
        false when Ranges ->
            choose(Old, New, Base, maps:get(row_index, Before, undefined),
                maps:get(row_index, View, undefined));
        false -> change(Old, New, Base)
    end,
    maps:merge(Metadata, Edit);
diff(_, View, _, _) -> maps:remove(row_index, View).

choose(Old, New, Base, undefined, undefined) -> change(Old, New, Base);
choose(Old, New, Base, {Scopes, {_, Before}}, {Scopes, {Units, After}}) ->
    %% A shared byte prefix or suffix may end inside a Unicode character.
    %% This gives a lower bound on the insertion size without counting text.
    Prefix = binary:longest_common_prefix([Old, New]),
    Suffix = binary:longest_common_suffix([Old, New]),
    Span = byte_size(New) - Prefix - Suffix,
    case Span > 128 of
        true ->
            Sources = #{Ref => [Offset, Length] || {Ref, _, _, Offset, Length} <- Before},
            Parts = parts(After, New, Sources, 0, []),
            Candidate = #{base => Base, parts => Parts, units => Units},
            case Parts =/= [New] andalso iolist_size(json:encode(Candidate)) < Span of
                true -> Candidate;
                false -> change(Old, New, Base)
            end;
        false -> change(Old, New, Base)
    end;
choose(Old, New, Base, {Scopes, _}, {Scopes, _}) -> change(Old, New, Base);
choose(_, New, _, _, _) -> #{html => New}.

%% Only identical retained row references may be copied. Collapse adjacent
%% runs into one range. Everything between runs comes from the new HTML.
parts([], Html, _, Pos, Acc) ->
    lists:reverse(literal(Html, Pos, byte_size(Html), Acc));
parts([{Ref, Start, Size, _, _} | Rest], Html, Sources, Pos, Acc) ->
    case Sources of
        #{Ref := [Offset, Len] = Range} ->
            Next = case literal(Html, Pos, Start, Acc) of
                [[At, N] | Tail] when At + N =:= Offset -> [[At, N + Len] | Tail];
                Other -> [Range | Other]
            end,
            parts(Rest, Html, Sources, Start + Size, Next);
        _ -> parts(Rest, Html, Sources, Pos, Acc)
    end.

literal(_, Pos, Pos, Acc) -> Acc;
literal(Html, Pos, End, Acc) -> [binary:part(Html, Pos, End - Pos) | Acc].

change(Old, New, Base) ->
    Start = boundary(New, binary:longest_common_prefix([Old, New]), -1),
    <<_:Start/binary, OldRest/binary>> = Old,
    <<Prefix:Start/binary, NewRest/binary>> = New,
    Shared = binary:longest_common_suffix([OldRest, NewRest]),
    End = boundary(NewRest, byte_size(NewRest) - Shared, 1),
    <<Insert:End/binary, Suffix/binary>> = NewRest,
    Delta = #{base => Base, prefix => code_points(Prefix, 0),
        suffix => code_points(Suffix, 0), insert => Insert},
    %% The escaped insertion contributes exactly the same bytes to both
    %% encodings. Compare what remains. Only short shared spans can lose,
    %% so a large region never has to be encoded just to estimate its size.
    Overhead = iolist_size(json:encode(Delta#{insert := <<>>})),
    case byte_size(Prefix) + byte_size(Suffix) >= Overhead orelse
            Overhead < iolist_size(json:encode(#{html => <<Prefix/binary, Suffix/binary>>})) of
        true -> Delta;
        false -> #{html => New}
    end.

%% A byte match can split a UTF-8 character. Include that whole character
%% in the edit by moving the start back or the end forward.
boundary(Html, Offset, Step) ->
    case Html of
        <<_:Offset/binary, 2#10:2, _/bitstring>> -> boundary(Html, Offset + Step, Step);
        _ -> Offset
    end.

code_points(<<_/utf8, Rest/binary>>, Count) -> code_points(Rest, Count + 1);
code_points(<<>>, Count) -> Count.
