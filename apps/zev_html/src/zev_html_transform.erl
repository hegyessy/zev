-module(zev_html_transform).
-moduledoc """
Compiler diagnostics for modules that include `zev_html.hrl`.

Element macros expand directly to `zev_html` calls. Helpers return ordinary
Erlang values. Return siblings as a list, for example `[?H1(Title), ?P(Body)]`.

A `maybe` body and each `else` clause return one value. Return a list
for siblings. A failed `?=` without `else` returns the unmatched value,
which must itself be valid in the surrounding expression.

The compiler warns about discarded elements and rejects mistakes it can
identify in literal children and attributes. Computed values still receive
the usual runtime checks. The transform never runs view code.
""".
-compile(warn_missing_doc).
-export([parse_transform/2, parse_transform_info/0, format_error/1]).

-define(HTML(Op), {remote, _, {atom, _, zev_html}, {atom, _, Op}}).
-define(NODE(Op), (Op =:= element orelse Op =:= void orelse Op =:= fragment orelse
                   Op =:= document orelse Op =:= text orelse Op =:= raw)).
-define(SIGNED(Sign, Kind), ((Sign =:= '+' orelse Sign =:= '-') andalso
    (Kind =:= integer orelse Kind =:= float orelse Kind =:= char))).

-doc "Request line and column locations for diagnostics.".
-spec parse_transform_info() -> #{error_location := column}.
parse_transform_info() -> #{error_location => column}.

-doc """
Pass through the original forms, adding any diagnostic forms next to their
function. OTP associates them with the current file and handles warnings
according to the caller's compiler options.
""".
-spec parse_transform([erl_parse:abstract_form() | erl_parse:form_info()], [compile:option()]) ->
    [erl_parse:abstract_form() | erl_parse:form_info()].
parse_transform(Forms, _Options) ->
    lists:flatmap(fun
        ({function, _, _, _, Clauses} = Form) -> scan(Clauses) ++ [Form];
        (Form) -> [Form]
    end, Forms).

%% Track only how an expression's result is used. Arguments, selectors
%% and comprehension qualifiers have their own ordinary Erlang meaning.
scan(Expr) -> scan(Expr, value).

scan({'fun', A, _}, {child, _}) -> invalid(A, function_child);
scan({named_fun, A, _, _}, {child, _}) -> invalid(A, function_child);
scan({clause, _, _, _, Body}, Use) -> body(Body, Use);
scan({block, _, Body}, Use) -> body(Body, Use);
scan({match, _, _, Expr}, Use) when Use =/= discarded -> scan(Expr, Use);
scan({'case', _, Expr, Clauses}, Use) -> scan(Expr) ++ scan(Clauses, Use);
scan({'if', _, Clauses}, Use) -> scan(Clauses, Use);
scan({'maybe', _, Body}, Use) -> body(Body, {no_else, Use});
scan({'maybe', _, Body, {'else', _, Clauses}}, Use) -> body(Body, Use) ++ scan(Clauses, Use);
scan({'receive', _, Clauses}, Use) -> scan(Clauses, Use);
scan({'receive', _, Clauses, Timeout, Body}, Use) ->
    scan(Clauses, Use) ++ scan(Timeout) ++ body(Body, Use);
scan({'try', _, Body, Of, Catch, After}, Use) ->
    Protected = case Of of [] -> Use; _ -> value end,
    body(Body, Protected) ++ scan(Of, Use) ++ scan(Catch, Use) ++ body(After, discarded);
scan({op, _, Op, Test, Result}, Use) when Op =:= 'andalso'; Op =:= 'orelse' ->
    scan(Test) ++ scan(Result, Use);
scan({op, _, '++', Left, Right}, Use) when Use =/= attributes -> scan(Left, Use) ++ scan(Right, Use);
scan({cons, _, Head, Tail}, Use) when Use =/= attributes -> scan(Head, Use) ++ scan(Tail, Use);
scan({lc, _, Head, Qualifiers}, Use) when Use =/= attributes -> scan(Head, Use) ++ scan(Qualifiers);
scan({call, _, ?HTML(fragment), [Children]}, {child, _} = Use) -> scan(Children, Use);
scan({call, _, ?HTML(Op), Args} = Call, Use) -> check(Call, Use) ++ arguments(Op, Args);
scan({string, _, _} = S, Use) -> check(S, Use);
scan(T, Use) when is_tuple(T) -> check(T, Use) ++ scan(tuple_to_list(T));
scan(L, Use) when is_list(L) -> lists:flatmap(fun(E) -> scan(E, Use) end, L);
scan(_, _) -> [].

body([], _) -> [];
%% A final ?= without else returns its right side on both paths. An
%% earlier ?= or one with else can consume a value that is never a child.
body([{maybe_match, _, _, Expr}], {no_else, Use}) when Use =/= discarded -> scan(Expr, Use);
body([Last], {no_else, Use}) -> scan(Last, Use);
body([Last], Use) -> scan(Last, Use);
body([Expr | Rest], Use) -> scan(Expr, discarded) ++ body(Rest, Use).

arguments(element, [Tag, Attrs, Children]) ->
    scan(Tag) ++ scan(Attrs, attributes) ++ scan(Children, {child, Tag});
arguments(element, [Tag, Children]) -> scan(Tag) ++ scan(Children, {child, Tag});
arguments(void, [Tag, Attrs]) -> scan(Tag) ++ scan(Attrs, attributes);
arguments(Op, [Children]) when Op =:= fragment; Op =:= document; Op =:= render; Op =:= normalize ->
    scan(Children, {child, unknown});
arguments(_, Args) -> scan(Args).

check({call, A, ?HTML(Op), _}, discarded) when ?NODE(Op) ->
    [{warning, {erl_anno:location(A), ?MODULE, discarded_html}}];
check(Expr, {child, Tag}) -> child(Tag, Expr);
check(Expr, attributes) -> attributes(Expr);
check(_, _) -> [].

child(_, {string, A, [_ | _]}) -> invalid(A, implicit_charlist);
child(_, {map, A, _}) -> invalid(A, map_child);
child(_, {op, A, Sign, {Kind, _, _}}) when ?SIGNED(Sign, Kind) -> invalid(A, invalid_child);
child(_, {Kind, A, _}) when Kind =:= atom; Kind =:= integer; Kind =:= float; Kind =:= char ->
    invalid(A, invalid_child);
child(Tag, {call, A, ?HTML(Op), _}) when Op =:= element; Op =:= void; Op =:= raw ->
    case name(Tag) of
        {_, Lower} ->
            case zev_html_tags:text_mode(Lower) of
                normal -> [];
                unsupported -> [];
                _ -> invalid(A, {text_only, Lower})
            end;
        _ -> []
    end;
child(_, _) -> [].

%% Only decode literal names, never run user code. Use the same ASCII
%% folding and validation as the constructors, including for omitted values.
name({atom, _, Name}) -> checked_name(Name);
name({bin, _, Segments} = Bin) ->
    case lists:all(fun literal_segment/1, Segments) of
        true -> checked_name(erl_parse:normalise(Bin));
        false -> dynamic
    end;
name(_) -> dynamic.

%% Leave expressions, explicit sizes and conversions to the compiler.
literal_segment({bin_element, _, {string, _, _}, default, [utf8]}) -> true;
literal_segment({bin_element, _, {Kind, _, _}, default, default}) ->
    Kind =:= string orelse Kind =:= integer orelse Kind =:= char;
literal_segment(_) -> false.

checked_name(Name) ->
    try
        [Lower] = maps:keys(zev_html:attrs([{Name, <<>>}])),
        {Name, Lower}
    catch error:{invalid_html, invalid_attribute_name, _} -> invalid
    end.

attributes({map, _, Fields}) -> fields(lists:reverse(Fields), #{}, true);
attributes({map, _, _, Fields}) -> fields(lists:reverse(Fields), #{}, true);
attributes({bin, A, _}) -> invalid(A, expected_attributes);
attributes(Expr) -> wrong_literal(Expr, expected_attributes).

%% A computed key can overwrite an earlier value, but it cannot remove a
%% key. Keep checking names and collisions on both sides of it.
fields([], _, _) -> [];
fields([{_, _, Key, Value} | Rest], Seen, CheckValues) ->
    A = element(2, Key),
    case name(Key) of
        dynamic -> wrong_literal(Key, invalid_attribute_name) ++ fields(Rest, Seen, false);
        invalid -> invalid(A, invalid_attribute_name) ++ fields(Rest, Seen, CheckValues);
        {KeyName, Lower} ->
            case Seen of
                #{Lower := {KeyName, _}} -> fields(Rest, Seen, CheckValues);
                #{Lower := {_, Other}} ->
                    invalid(Other, duplicate_attribute) ++ fields(Rest, Seen, CheckValues);
                _ ->
                    Errors = case CheckValues of true -> attribute(Lower, Value); false -> [] end,
                    Errors ++ fields(Rest, Seen#{Lower => {KeyName, A}}, CheckValues)
            end
    end.

attribute(_, {atom, _, undefined}) -> [];
attribute(Name, {atom, A, V}) when is_boolean(V) ->
    case zev_html_tags:boolean(Name) of
        true -> [];
        false -> invalid(A, invalid_boolean_attribute)
    end;
attribute(_, Expr) -> wrong_literal(Expr, invalid_attribute_value).

%% Other than the cases above, these shapes are invalid as an attribute
%% map, name or value. Leave computed binaries and unknown results alone.
wrong_literal({call, A, ?HTML(Op), _}, Reason) when ?NODE(Op) -> invalid(A, Reason);
wrong_literal({op, A, Sign, {Kind, _, _}}, Reason) when ?SIGNED(Sign, Kind) -> invalid(A, Reason);
wrong_literal({Kind, A, _}, Reason)
        when Kind =:= string; Kind =:= atom; Kind =:= integer;
             Kind =:= char; Kind =:= float; Kind =:= tuple; Kind =:= map;
             Kind =:= 'fun' -> invalid(A, Reason);
wrong_literal({nil, A}, Reason) -> invalid(A, Reason);
wrong_literal({Kind, A, _, _}, Reason) when Kind =:= cons; Kind =:= lc -> invalid(A, Reason);
wrong_literal(_, _) -> [].

invalid(A, Reason) -> [{error, {erl_anno:location(A), ?MODULE, Reason}}].

-doc "Format an HTML compiler diagnostic without including application data.".
-spec format_error(term()) -> unicode:chardata().
format_error(function_child) ->
    "HTML children cannot be functions. Pass a list such as [First, Second] or call a helper";
format_error(discarded_html) ->
    "This HTML is discarded. Return siblings in a list such as [First, Second]";
format_error(expected_attributes) ->
    "Expected an attribute map here. To render two children, pass [First, Second] as one argument";
format_error(implicit_charlist) ->
    "HTML text must be a binary. Use ~\"text\" or zev_html:text/1 for a character list";
format_error(map_child) ->
    "An attribute map needs a children argument. Use [] for an empty element";
format_error(invalid_child) ->
    "Expected an HTML node, binary or list of children. Convert other values to text explicitly";
format_error(invalid_attribute_name) ->
    "Use an atom or binary for an HTML attribute name. Start with an ASCII letter, "
    "then use letters, digits, _, -, :, or .";
format_error(duplicate_attribute) ->
    "Keep only one copy of this HTML attribute. Names are case-insensitive";
format_error(invalid_boolean_attribute) ->
    "This attribute takes text. Use a binary value or undefined to omit it";
format_error(invalid_attribute_value) ->
    "Use binary text, true or false for an HTML boolean attribute, or undefined to omit the attribute";
format_error({text_only, Tag}) ->
    io_lib:format("<~s> only accepts text. Pass a binary instead of markup", [Tag]).
