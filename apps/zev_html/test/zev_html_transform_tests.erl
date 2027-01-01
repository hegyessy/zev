-module(zev_html_transform_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zev_html/include/zev_html.hrl").
-include_lib("zev_html/include/zev_html.hrl").

composition_test() ->
    Rows = [{~"Title", ~"A & B"}, {~"Date", ~"2024-02-29"}],
    ?assertEqual(~"<section><h1>Book</h1><dl><dt>Title</dt><dd>A &amp; B</dd><dt>Date</dt><dd>2024-02-29</dd></dl><button>Save</button><a>Discard</a></section>",
                 html(section(Rows))),
    ?assertEqual(~"<section><h1>Book</h1><dl></dl><button>Save</button><a>Discard</a><p>No data</p></section>",
                 html(section([]))).

section(Rows) ->
    ?Section([
        ?H1(~"Book"),
        ?Dl([[?Dt(Key), ?Dd(Value)] || {Key, Value} <:- Rows]),
        actions(review),
        [?P(~"No data") || Rows =:= []]
    ]).

actions(review) -> [?Button(~"Save"), ?A(~"Discard")].

strict_rows_test() ->
    Bad = #{title => ~"Missing value"},
    ?assertError({badmatch, Bad}, section([{~"Title", ~"Book"}, Bad])).

zip_children_test() ->
    Pairs = fun(Keys, Values) ->
        ?Dl([[?Dt(K), ?Dd(V)] || K <- Keys && V <- Values])
    end,
    ?assertEqual(~"<dl><dt>Title</dt><dd>A &amp; B</dd><dt>Author</dt><dd>Ada</dd></dl>",
                 html(Pairs([~"Title", ~"Author"], [~"A & B", ~"Ada"]))),
    ?assertError({bad_generators, _}, Pairs([~"Title"], [])),
    ?assertError({bad_generators, _}, Pairs([], [~"Book"])).

maybe_children_test() ->
    ?assertEqual(~"<div><h1>title</h1><p>body</p></div>", html(maybe_children({ok, ~"title"}, ok))),
    ?assertEqual(~"<div><h1>Missing</h1><p>Retry</p></div>", html(maybe_children(not_found, ok))),
    ?assertEqual(~"<div><h1>Private</h1><p>Sign in</p></div>", html(maybe_children({ok, ~"title"}, denied))).

maybe_children(Result, Access) ->
    ?Div(maybe
        {ok, Title} ?= Result,
        Heading = ?H1(Title),
        ok ?= Access,
        [Heading, ?P(~"body")]
    else
        not_found -> [?H1(~"Missing"), ?P(~"Retry")];
        denied -> [?H1(~"Private"), ?P(~"Sign in")]
    end).

maybe_without_else_test() ->
    View = fun(Result) ->
        ?Div(maybe
            {ok, Title} ?= Result,
            [?H1(Title), ?P(~"body")]
        end)
    end,
    ?assertEqual(~"<div><h1>title</h1><p>body</p></div>", html(View({ok, ~"title"}))),
    ?assertEqual(~"<div>Waiting</div>", html(View(~"Waiting"))),
    ?assertError({invalid_html, invalid_child, [{child, 1}]}, View({error, missing})).

maybe_values_test() ->
    Label = maybe {ok, T} ?= {ok, ~"Save"}, string:uppercase(T) end,
    ?assertEqual(~"<button>SAVE</button>", html(?Button(Label))),
    ?assertEqual(2, byte_size(maybe {ok, V} ?= {ok, ~"OK"}, V end)).

maybe_scope_test() ->
    ?assertMatch({error, [{_, [{_, erl_lint, {unsafe_var, 'Title', {'maybe', _}}}]}], _},
        compile_source(~"""
            _ = ?Div(maybe {ok, Title} ?= flag(), ?H1(Title) end),
            ?P(Title)
            """, [])).

maybe_diagnostics_test() ->
    %% The original collecting-block syntax must not silently discard the heading.
    {error, [{_, [{_, zev_html_transform, function_child}]}], []} =
        compile_source(~B|?Div(fun() -> maybe {ok, T} ?= {ok, ~"title"}, ?H1(T), ?P(~"body") end end)|, []),
    {error, [], [{_, [{_, zev_html_transform, discarded_html}]}]} =
        compile_source(~B|?Div(maybe ok ?= flag(), [] else _ -> ?Br(), ?P(~"Last") end)|, [warnings_as_errors]),
    {error, [{_, [{_, zev_html_transform, function_child}]}], []} =
        compile_source(~"?Div(maybe _ ?= fun flag/0 end)", []),
    {error, [{_, [{_, zev_html_transform, map_child}]}], []} =
        compile_source(~"?Div(maybe _ ?= #{} end)", []),
    %% An intermediate match unpacks the map. The fallback handles the element
    %% before it could reach a text-only parent.
    {ok, html_compile_fixture, _, []} = compile_source(~"""
        ?Div(maybe #{name := N} ?= #{name => ~"Ada"}, ?P(N) end)
        """, [warnings_as_errors]),
    {ok, html_compile_fixture, _, []} = compile_source(~"""
        ?Title(maybe [] ?= ?Strong(~"Not text") else _ -> ~"Fallback" end)
        """, [warnings_as_errors]).

ordinary_funs_test() ->
    Item = fun(Name) -> ?Li(Name) end,
    ?assertEqual(~"<ul><li>Zoë</li></ul>", html(?Ul(lists:map(Item, [~"Zoë"])))),
    Callback = fun() -> self() ! invoked, ~"no" end,
    ?assertError({invalid_html, invalid_child, [{child, 1}]}, ?Div(Callback)),
    receive invoked -> ?assert(false) after 0 -> ok end.

function_children_test() ->
    lists:foreach(fun(Content) ->
        {error, [{_, [{{5, _}, zev_html_transform, function_child}]}], []} =
            compile_source(Content, [])
    end, [~B|?Div(fun() -> ?H1(~"Title"), ?P(~"Body") end)|,
          ~"?P(#{}, fun(_) -> [] end)",
          ~"?Fragment(fun flag/0)",
          ~"zev_html:normalize(fun flag/0)",
          ~"?P(_Content = fun() -> [] end)",
          ~"?Document(fun() -> ?Html([]) end)",
          ~"?Ul([fun Named() -> Named() end])",
          ~B|?Div([?Br()] ++ [fun() -> ?Span(~"A") end])|,
          ~"?Div(case flag() of true -> fun() -> [] end; false -> [] end)"]),
    ?assertNotEqual(nomatch, string:find(zev_html_transform:format_error(function_child), "list")).

diagnostics_preserve_source_test() ->
    {ok, Tokens, _} = erl_scan:string(
        ~S|view() -> zev_html:void(br), zev_html:element(p, "Oops").|, {42, 1}),
    {ok, Form} = erl_parse:parse_form(Tokens),
    ?assertMatch([{warning, {{42, 11}, zev_html_transform, discarded_html}},
                  {error, {{42, _}, zev_html_transform, implicit_charlist}},
                  Form], zev_html_transform:parse_transform([Form], [])).

discarded_siblings_test() ->
    Actions = ~"""
        ?Div(case flag() of
            true ->
                ?Button(~"Save"),
                ?A(~"Discard");
            false -> []
        end)
        """,
    {ok, html_compile_fixture, _, [{_, [{{7, 10}, zev_html_transform, discarded_html}]}]} =
        compile_source(Actions, []),
    Search = ~"""
        [?Button(Name) || Name <- [~"Mira"]],
        [?P(~"More") || flag()]
        """,
    {error, [], [{_, [{{5, 12}, zev_html_transform, discarded_html}]}]} =
        compile_source(Search, [warnings_as_errors]),
    {ok, html_compile_fixture, _, [{_, [{{_, _}, zev_html_transform, discarded_html}]}]} =
        compile_source(~B|case flag() of true -> ?Button(~"Save"); false -> [] end, ?A(~"Discard")|, []),
    {ok, html_compile_fixture, _, []} = compile_source(
        ~"?Div([?Button(~\"Save\"), [?A(~\"Discard\") || flag()]])", [warnings_as_errors]).

literal_mistakes_test() ->
    {error, [{_, Issues}], []} = compile_source(~"""
        ?Div([
            ?Div(?Dt(~"Saved now"), ?Dd(~"2024-02-29")),
            ?Button("Save"),
            ?Input(#{maxlength => 120}),
            ?Title(?Strong(~"Edit"))
        ])
        """, []),
    ?assertMatch([{{6, 11}, zev_html_transform, expected_attributes},
                  {{7, 13}, zev_html_transform, implicit_charlist},
                  {{8, 27}, zev_html_transform, invalid_attribute_value},
                  {{9, 13}, zev_html_transform, {text_only, ~"title"}}], Issues).

nested_mistakes_test() ->
    {error, [{_, Issues}], []} = compile_source(~"""
        ?Div([
            ?Title(?Fragment([?Strong(~"Book")])),
            ?Input(case flag() of true -> #{}; false -> ?Br() end),
            ?Input(#{value => []}),
            ?P(#{class => [~"one", ~"two"]}, []),
            ?Div([], ~"Hello")
        ])
        """, []),
    ?assertMatch([{{6, _}, zev_html_transform, {text_only, ~"title"}},
                  {{7, _}, zev_html_transform, expected_attributes},
                  {{8, _}, zev_html_transform, invalid_attribute_value},
                  {{9, _}, zev_html_transform, invalid_attribute_value},
                  {{10, _}, zev_html_transform, expected_attributes}], Issues).

literal_attributes_test() ->
    {error, [{_, Issues}], []} = compile_source(~"""
        ?Form(#{'aria-hidden' => false}, [
            ?Input(#{id => undefined, ~"ID" => ~"book"}),
            ?Input(#{~"a b" => ~"x"}),
            ?Input(#{"id" => ~"book"})
        ])
        """, []),
    ?assertMatch([{{5, _}, zev_html_transform, invalid_boolean_attribute},
                  {{6, _}, zev_html_transform, duplicate_attribute},
                  {{7, _}, zev_html_transform, invalid_attribute_name},
                  {{8, _}, zev_html_transform, invalid_attribute_name}], Issues),
    {ok, html_compile_fixture, _, []} = compile_source(~"""
        Key = case flag() of true -> id; false -> class end,
        Suffix = atom_to_binary(Key),
        ?Input(#{id => 12, Key => ~"book", ~"REQUIRED" => true, <<"data-", Suffix/binary>> => Suffix})
        """, [warnings_as_errors]).

literal_boundaries_test() ->
    {error, [{_, Issues}], []} = compile_source(~"""
        Key = atom_to_binary(flag()),
        ?Div([
            ?P(-1),
            ?Input(#{maxlength => +2}),
            ?Input(#{<<>> => ~"empty"}),
            ?Input(#{id => ~"a", Key => ~"key", <<"I", $D>> => ~"b"}),
            ?Input(#{~"bad key" => ~"x", Key => ~"key"}),
            ?Script(zev_html:raw(~"unsafe")),
            ?Style(?Span(~"text")),
            ?Textarea(?Br())
        ])
        """, []),
    ?assertMatch([{{7, _}, zev_html_transform, invalid_child},
                  {{8, _}, zev_html_transform, invalid_attribute_value},
                  {{9, _}, zev_html_transform, invalid_attribute_name},
                  {{10, _}, zev_html_transform, duplicate_attribute},
                  {{11, _}, zev_html_transform, invalid_attribute_name},
                  {{12, _}, zev_html_transform, {text_only, ~"script"}},
                  {{13, _}, zev_html_transform, {text_only, ~"style"}},
                  {{14, _}, zev_html_transform, {text_only, ~"textarea"}}], Issues).

computed_values_test() ->
    Render = fun(Attrs, Child) -> html(?Title(Attrs, Child)) end,
    ?assertError({invalid_html, implicit_charlist, [{child, 1}]}, Render(#{}, "Hello")),
    ?assertError({invalid_html, invalid_child, [{child, 1}]}, Render(#{}, -1)),
    ?assertError({invalid_html, {text_only, ~"title"}, [{child, 1}]}, Render(#{}, ?Br())),
    ?assertError({invalid_html, invalid_attribute_name, []}, Render(#{<<>> => ~"x"}, [])),
    ?assertError({invalid_html, {invalid_boolean_attribute, ~"hidden"}, [{attribute, ~"hidden"}]},
        Render(#{hidden => true}, [])),
    ?assertError({invalid_html, {invalid_attribute_value, ~"id"}, [{attribute, ~"id"}]},
        Render(#{id => 1}, [])),
    ?assertError({invalid_html, {duplicate_attribute, ~"id"}, [{attribute, ~"id"}]},
        Render(#{id => ~"a", ~"ID" => ~"b"}, [])).

result_positions_test() ->
    {error, [{_, [{{_, _}, zev_html_transform, invalid_child}]}], []} =
        compile_source(~B|?Div(case flag() of true -> ?P(~"Yes"); false -> false end)|, []),
    {error, [{_, [{{_, _}, zev_html_transform, map_child}]}], []} =
        compile_source(~B|?Button(#{type => ~"submit"})|, []),
    {ok, html_compile_fixture, _, []} = compile_source(~"""
        ?Div(maybe
            {ok, Title} ?= {ok, ~"Book"},
            [?H1(Title), ?P(~"Save")]
        else
            _ -> []
        end)
        """, [warnings_as_errors]),
    %% A generic binary tag can contain non-byte code points. Its validity
    %% belongs to the constructor, and must never crash the transform.
    {ok, html_compile_fixture, _, []} =
        compile_source(~B|zev_html:element(<<"工具">>, ?P(~"ok"))|, [warnings_as_errors]).

ordinary_values_test() ->
    {ok, html_compile_fixture, _, []} = compile_source(~"""
        Label = case flag() of true -> put(saved, true), ~"Save"; false -> ~"Review" end,
        _ = ?P(~"Deliberately ignored"),
        ?Div([?Button(#{disabled => false}, Label),
              ?P(zev_html:text("OK")),
              ?Dl([[?Dt(K), ?Dd(V)] || {K, V} <:- []])])
        """, [warnings_as_errors]).

expression_diagnostics_test() ->
    lists:foreach(fun(Content) ->
        {ok, html_compile_fixture, _, [{_, [{{_, _}, zev_html_transform, discarded_html}]}]} =
            compile_source(Content, [])
    end, [~B|?Div(maybe {ok, T} ?= {ok, ~"Title"}, ?H1(T), ?P(~"Last") end)|,
          ~"?Dl([begin ?Dt(K), ?Dd(V) end || {K, V} <- []])",
          ~B|?Div(try flag() of true -> ?H1(~"First"), ?Br() catch _:_ -> [] end)|,
          ~B|?P(receive after 0 -> ?Br(), ~"Last" end)|,
          ~B|zev_html:raw(~"<hr>"), ?Br()|,
          ~B|zev_html:text("Hi"), ?Br()|,
          ~B|flag() andalso ?P(~"Intro"), ?Br()|,
          ~B|flag() orelse ?P(~"Sorry"), ?Br()|]).

compile_source(Content, Options) ->
    Id = os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive])),
    Dir = filename:join(temp_dir(), "zev-html-compile-" ++ Id),
    Source = filename:join(Dir, "html_compile_fixture.erl"),
    ok = filelib:ensure_dir(Source),
    ok = file:write_file(Source, [~"""
        -module(html_compile_fixture).
        -include_lib("zev_html/include/zev_html.hrl").
        -export([run/0]).
        flag() -> true.
        run() ->
        """, ~" ", Content, ~".\n"]),
    try compile:noenv_file(Source, [binary, return_errors, return_warnings, nowarn_unused_function | Options])
    after ok = file:delete(Source), ok = file:del_dir(Dir)
    end.

temp_dir() -> case os:getenv("TMPDIR") of false -> "/tmp"; Dir -> Dir end.
html(Tree) -> iolist_to_binary(zev_html:render(Tree)).

compiler_hints_test() ->
    lists:foreach(fun({Reason, Guidance}) ->
        Text = unicode:characters_to_binary(zev_html_transform:format_error(Reason)),
        ?assertNotEqual(nomatch, binary:match(Text, Guidance))
    end, [{discarded_html, ~"[First, Second]"}, {expected_attributes, ~"attribute map"},
          {implicit_charlist, ~"zev_html:text/1"}, {map_child, ~"children"},
          {invalid_child, ~"text"}, {invalid_attribute_name, ~"ASCII letter"},
          {duplicate_attribute, ~"case-insensitive"}, {invalid_boolean_attribute, ~"undefined"},
          {invalid_attribute_value, ~"true or false"}, {{text_only, ~"title"}, ~"<title>"}]).
