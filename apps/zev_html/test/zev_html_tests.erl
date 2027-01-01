-module(zev_html_tests).
-include_lib("eunit/include/eunit.hrl").

classes_test() ->
    ?assertEqual(~"", zev_html:classes([])),
    ?assertEqual(~"", zev_html:classes([~"", {~"hidden", false}])),
    ?assertEqual(~"", zev_html:classes([{undefined, false}, {<<255>>, false}])),
    ?assertEqual(~"button primary busy", zev_html:classes([
        ~"button", {~"primary", true}, {~"muted", false}, ~"", {~"busy", true}])),
    ?assertEqual(~"p-4 rounded 東京 p-4", zev_html:classes([
        ~"p-4 rounded", zev_html:classes([{~"東京", true}]), ~"p-4"])),
    ?assertEqual(~" a\tb ", zev_html:classes([~" a\tb "])),
    ?assertEqual(~"<button class=\"a&amp;b quote&quot;\">Save</button>",
        html(zev_html:element(button,
            #{class => zev_html:classes([~"a&b", {~"quote\"", true}])}, ~"Save"))).

classes_failures_test() ->
    lists:foreach(fun(Value) ->
        ?assertError({invalid_html, invalid_class, [{class, 2}]},
            zev_html:classes([~"button", Value]))
    end, ["text", false, undefined, 1, #{}, [~"nested"], {~"x", 1}, {bad, true}]),
    ?assertError({invalid_html, invalid_classes, [{class, 1}]}, zev_html:classes(~"button")),
    ?assertError({invalid_html, invalid_classes, [{class, 2}]}, zev_html:classes([~"button" | bad])),
    ?assertError({invalid_html, invalid_utf8, [{class, 1}]}, zev_html:classes([<<255>>])),
    ?assertError({invalid_html, incomplete_utf8, [{class, 1}]},
        zev_html:classes([{<<16#C3>>, true}])).

conditional_attributes_test() ->
    ?assertEqual(#{}, zev_html:attrs([])),
    ?assertEqual(#{}, zev_html:attrs([{~"invalid name", <<255>>, false}])),
    Attrs = zev_html:attrs([{id, ~"save"}, {~"ARIA-EXPANDED", false},
        {~"aria-busy", true}, {~"aria-pressed", ~"mixed"}, {disabled, false},
        {required, true}, {value, undefined}, {title, ~"Hint", true},
        {~"aria-describedby", ~"help", false}]),
    ?assertEqual(#{~"id" => ~"save", ~"aria-expanded" => ~"false", ~"aria-busy" => ~"true",
        ~"aria-pressed" => ~"mixed", ~"required" => true, ~"title" => ~"Hint"},
        Attrs),
    ?assertEqual(#{~"title" => ~"included"}, zev_html:attrs([
        {title, ~"excluded", false}, {~"TITLE", ~"included", true}])),
    ?assertEqual(#{}, zev_html:attrs([{title, undefined}, {disabled, false}])),
    ?assertEqual(~"<button aria-expanded=\"false\" class=\"button active\" title=\"&lt;&amp;&quot;\">Save</button>",
        html(zev_html:element(button, zev_html:attrs([
            {~"aria-expanded", false}, {class, zev_html:classes([~"button", {~"active", true}])},
            {title, ~"<&\"", true}, {disabled, false}]), ~"Save"))).

conditional_attribute_failures_test() ->
    lists:foreach(fun(Value) ->
        ?assertError({invalid_html, invalid_attributes, []}, zev_html:attrs(Value))
    end, [#{}, [{title, ~"hint", undefined}], [title], [{title, ~"hint"} | bad]]),
    ?assertError({invalid_html, invalid_attribute_name, []}, zev_html:attrs([{~"a b", ~"x"}])),
    ?assertError({invalid_html, {duplicate_attribute, ~"title"}, [{attribute, ~"title"}]},
        zev_html:attrs([{title, undefined}, {~"TITLE", ~"hint", true}])),
    ?assertError({invalid_html, {invalid_boolean_attribute, ~"data-open"}, [{attribute, ~"data-open"}]},
        zev_html:attrs([{~"data-open", false}])),
    ?assertError({invalid_html, {invalid_attribute_value, ~"aria-pressed"}, [{attribute, ~"aria-pressed"}]},
        zev_html:attrs([{~"aria-pressed", mixed}])),
    ?assertError({invalid_html, invalid_utf8, [{attribute, ~"aria-label"}]},
        zev_html:attrs([{~"aria-label", <<255>>}])),
    ?assertError({invalid_html, {invalid_boolean_attribute, ~"aria-expanded"}, [{attribute, ~"aria-expanded"}]},
        zev_html:element(button, #{~"aria-expanded" => false}, ~"Open")).

immutable_constructors_test() ->
    ?assertEqual({element, ~"p", [], [{text, ~"Hi"}]}, zev_html:element(p, ~"Hi")),
    ?assertEqual({element, ~"my-card", [{~"class", ~"card"}], [{text, ~"Zoë 東京"}]},
        zev_html:element(~"MY-CARD", #{class => ~"card"}, zev_html:text("Zoë 東京"))),
    ?assertEqual({element, ~"br", [], []}, zev_html:void(br)),
    ?assertEqual({fragment, []}, zev_html:fragment([])),
    ?assertEqual({text, ~"\r\n"}, zev_html:text(~"\r\n")),
    ?assertEqual({element, ~"p", [{~"title", ~"\r\n"}], [{text, ~"\r"}, {text, ~"\n"}]},
        zev_html:element(p, #{title => ~"\r\n"}, [~"\r", ~"\n"])).

linear_construction_test() ->
    {module, zev_html} = code:ensure_loaded(zev_html),
    Session = trace:session_create(html_build, self(), []),
    try
        Name = {zev_html, name, 2},
        1 = trace:function(Session, Name, true, [call_count]),
        Nested = lists:foldl(fun(_, Child) ->
            zev_html:element(~"div", zev_html:fragment([Child]))
        end, ~"leaf", lists:seq(1, 40)),
        Html = zev_html:element(~"html", Nested),
        Tree = zev_html:document([zev_html:fragment(Html)]),
        ?assertEqual({call_count, 41}, trace:info(Session, Name, call_count)),
        ?assertEqual(1, length(binary:matches(html(Tree), ~"leaf")))
    after
        trace:session_destroy(Session)
    end.

hand_built_children_test() ->
    Child = {element, p, [{~"ID", ~"intro"}], [~"<Hi>"]},
    Parent = zev_html:element(section, Child),
    ?assertEqual({element, ~"section", [], [Child]}, Parent),
    ?assertEqual(~"<section><p id=\"intro\">&lt;Hi&gt;</p></section>", html(Parent)),
    Bad = {element, ~"a", [{~"href", <<255>>}], []},
    Wrapped = zev_html:fragment([~"before", Bad]),
    Tree = zev_html:document(zev_html:element(html, Wrapped)),
    Error = {invalid_html, invalid_utf8, [document, {child, 1}, {child, 2}, {attribute, ~"href"}]},
    ?assertError(Error, zev_html:normalize(Tree)),
    ?assertError(Error, zev_html:render(Tree)),
    %% The earlier text-only violation is checked after all child values.
    ?assertError({invalid_html, invalid_utf8, [{child, 2}]},
        zev_html:render([zev_html:element(title, Child), {raw, <<255>>}])).

direct_render_test() ->
    ?assertEqual(~"<p a=\"a&amp;�&quot;b\" disabled>🍵 &lt;&gt;&amp;�</p>",
        html({element, ~"p", [{~"a", <<"a&", 0, "\"b">>}, {~"disabled", true}],
            [{text, ~"🍵 <>&\0"}]})),
    ?assertError({invalid_html, {duplicate_attribute, ~"a"}, [{attribute, ~"a"}]},
        zev_html:render({element, ~"p", [{~"a", ~"1"}, {~"a", ~"2"}], []})),
    ?assertError({invalid_html, improper_children, [{child, 1}, {child, 2}]},
        zev_html:render([[~"one" | ~"bad tail"]])).

normalization_test() ->
    Tree = {fragment, [~"A\r", [], {fragment, [{text, <<>>}, ~"\nB", [~"\r", <<0>>]]},
                      {element, ~"SPAN", [{~"TITLE", ~"\r\n\r"}], [~"X", ~"Y"]},
                      {raw, ~"<b>\r\n\0</b>"}, ~"", ~"Z"]},
    Expected = {fragment, [{text, ~"A\nB\n�"},
        {element, ~"span", [{~"title", ~"\n\n"}], [{text, ~"XY"}]},
        {raw, ~"<b>\r\n\0</b>"}, {text, ~"Z"}]},
    ?assertEqual(Expected, zev_html:normalize(Tree)),
    ?assertEqual(Expected, zev_html:normalize(Expected)),
    ?assertEqual({text, ~"\n�"}, zev_html:normalize({text, <<13, 10, 0>>})),
    ?assertEqual({fragment, []}, zev_html:normalize([<<>>, []])),
    ?assertEqual({fragment, []}, zev_html:normalize(zev_html:text(<<>>))),
    ?assertEqual({fragment, [{text, ~"ab"}]},
        zev_html:normalize(zev_html:fragment([[~"a"], [[~"b"]]]))).

component_text_merging_test() ->
    Left = zev_html:fragment(zev_html:text(~"A\r")),
    Right = zev_html:fragment(zev_html:text(~"\nB")),
    ?assertEqual(~"<p>A\nB</p>", html(zev_html:element(p, [Left, Right]))),
    ?assertEqual(~"<p>A\n<span></span>\nB</p>",
        html(zev_html:element(p, [~"A\r", zev_html:element(span, []), ~"\nB"]))).

escaping_test() ->
    Tree = zev_html:element(p, #{title => ~"\"<&> '"}, ~"<>&\" '&amp;"),
    ?assertEqual(~"<p title=\"&quot;&lt;&amp;&gt; '\">&lt;&gt;&amp;\" '&amp;amp;</p>", html(Tree)),
    ?assertEqual(~"<p>Zażółć 🦊 東京</p>", html(zev_html:element(p, ~"Zażółć 🦊 東京"))),
    ?assertEqual(~"<p>�</p>", html(zev_html:element(p, <<0>>))),
    ?assertEqual(~"<p title=\"�\"></p>", html(zev_html:element(p, #{title => <<0>>}, []))).

attributes_test() ->
    ?assertEqual(~"<p hidden=\"\"></p>", html(zev_html:element(p, #{hidden => ~""}, []))),
    ?assertEqual(~"<p hidden=\"until-found\"></p>",
        html(zev_html:element(p, #{hidden => ~"until-found"}, []))),
    Tree = zev_html:element(input, #{type => ~"checkbox", checked => true,
        disabled => false, value => ~"", title => undefined, ~"data-ready" => ~"false"}, []),
    ?assertEqual(~"<input checked data-ready=\"false\" type=\"checkbox\" value=\"\">", html(Tree)),
    ?assertEqual(~"<p z=\"last\" a=\"first\" inert></p>",
        html({element, p, [{z, ~"last"}, {a, ~"first"}, {inert, true}], []})),
    ?assertEqual(~"<p></p>", html({element, p, [{title, undefined}, {inert, false}], []})),
    ?assertEqual([{~"a", ~"1"}, {~"z", ~"2"}],
        element(3, zev_html:element(p, #{z => ~"2", a => ~"1"}, []))).

attribute_failures_test() ->
    ?assertError({invalid_html, invalid_attributes, []}, zev_html:element(p, [], [])),
    ?assertError({invalid_html, {duplicate_attribute, ~"class"}, [{attribute, ~"class"}]},
        zev_html:element(p, #{class => ~"a", ~"CLASS" => ~"b"}, [])),
    ?assertError({invalid_html, {duplicate_attribute, ~"class"}, [{attribute, ~"class"}]},
        zev_html:normalize({element, p, [{class, undefined}, {~"CLASS", ~"b"}], []})),
    ?assertError({invalid_html, invalid_attributes, []},
        zev_html:render({element, p, [{title, ~"ok"} | bad], []})),
    ?assertError({invalid_html, invalid_attributes, []},
        zev_html:render({element, p, #{title => ~"wrong shape"}, []})),
    lists:foreach(fun(Name) ->
        lists:foreach(fun(Value) ->
            ?assertError({invalid_html, {invalid_boolean_attribute, Name}, [{attribute, Name}]},
                zev_html:element(p, #{Name => Value}, []))
        end, [true, false])
    end, [~"class", ~"aria-hidden", ~"data-ready", ~"hidden"]),
    lists:foreach(fun(Value) ->
        ?assertError({invalid_html, {invalid_attribute_value, ~"title"}, [{attribute, ~"title"}]},
            zev_html:element(p, #{title => Value}, []))
    end, [42, value, "text", #{}, [], {text, ~"x"}]).

name_validation_test() ->
    lists:foreach(fun(Name) ->
        ?assertError({invalid_html, invalid_name, [tag]}, zev_html:element(Name, [])),
        ?assertError({invalid_html, invalid_attribute_name, []}, zev_html:element(p, #{Name => ~"v"}, []))
    end, [~"", ~"1p", ~"a b", ~"a\"", ~"a=", ~"é", 1, []]),
    ?assertEqual(~"<my-widget data_name=\"x\" foo.bar=\"y\" x:y=\"z\"></my-widget>",
        html(zev_html:element(~"My-Widget", #{~"data_name" => ~"x", ~"foo.bar" => ~"y", ~"x:y" => ~"z"}, []))).

void_elements_test() ->
    lists:foreach(fun(Tag) ->
        ?assertEqual(<<"<", Tag/binary, ">">>, html(zev_html:void(Tag))),
        ?assertError({invalid_html, {void_children, Tag}, []}, zev_html:element(Tag, ~"child")),
        ?assertError({invalid_html, {void_children, Tag}, []},
            zev_html:render({element, Tag, [], [{text, ~"child"}]}))
    end, [~"area", ~"base", ~"br", ~"col", ~"embed", ~"hr", ~"img", ~"input",
          ~"link", ~"meta", ~"source", ~"track", ~"wbr"]),
    ?assertError({invalid_html, {not_void, ~"p"}, []}, zev_html:void(p)),
    ?assertEqual(~"<div></div>", html(zev_html:element('div', []))).

document_test() ->
    Html = zev_html:element(html, #{lang => ~"en"},
        [zev_html:element(head, []), zev_html:element(body, ~"Hello")]),
    Document = zev_html:document([[zev_html:fragment([Html])]]),
    ?assertEqual({document, Html}, Document),
    ?assertEqual(~"<!doctype html><html lang=\"en\"><head></head><body>Hello</body></html>", html(Document)),
    ?assertEqual({document, {element, ~"html", [], []}},
        zev_html:normalize({document, {element, ~"HTML", [], []}})),
    lists:foreach(fun(Content) ->
        ?assertError({invalid_html, invalid_document, []}, zev_html:document(Content))
    end, [[], [Html, Html], zev_html:element(p, []), ~"text"]),
    ?assertError({invalid_html, invalid_document, []},
        zev_html:render({document, {element, body, [], []}})),
    ?assertError({invalid_html, nested_document, [{child, 1}]},
        zev_html:fragment(Document)),
    ?assertError({invalid_html, nested_document, [document, {child, 1}]},
        zev_html:render({document, {element, html, [], [Document]}})).

raw_boundary_test() ->
    Raw = zev_html:raw([~"<b>", [~"&\r\n", [0]], ~"</b>"]),
    ?assertEqual({raw, ~"<b>&\r\n\0</b>"}, Raw),
    ?assertEqual(~"<p><b>&\r\n\0</b>&lt;b&gt;</p>", html(zev_html:element(p, [Raw, ~"<b>"]))),
    ?assertEqual(Raw, zev_html:normalize(Raw)),
    ?assertError({invalid_html, invalid_raw, []}, zev_html:raw([16#1f98a])),
    ?assertError({invalid_html, invalid_raw, []}, zev_html:raw([~"ok" | bad])),
    ?assertError({invalid_html, invalid_child, []}, zev_html:render({zev_html, ~"<p>trusted</p>"})).

unicode_validation_test() ->
    ?assertEqual({text, ~"🦊 東京"}, zev_html:text([16#1f98a, 32, [16#6771, 16#4eac]])),
    ?assertEqual({text, ~"é🦊"}, zev_html:text([~"é", [16#1f98a]])),
    lists:foreach(fun(Bad) ->
        ?assertError({invalid_html, invalid_utf8, []}, zev_html:text(Bad)),
        ?assertError({invalid_html, invalid_utf8, []}, zev_html:raw(Bad)),
        ?assertError({invalid_html, invalid_utf8, [{child, 1}]}, zev_html:element(p, Bad)),
        ?assertError({invalid_html, invalid_utf8, [{attribute, ~"title"}]},
            zev_html:element(p, #{title => Bad}, []))
    end, [<<255>>, <<16#c0, 16#af>>, <<16#ed, 16#a0, 16#80>>]),
    ?assertError({invalid_html, incomplete_utf8, []}, zev_html:text(<<16#e2, 16#82>>)),
    ?assertError({invalid_html, incomplete_utf8, []}, zev_html:raw(<<16#e2>>)),
    ?assertError({invalid_html, incomplete_utf8, [{child, 1}]},
        zev_html:render({fragment, [{text, <<16#f0, 16#9f>>}]})),
    ?assertError({invalid_html, invalid_text, []}, zev_html:text(42)),
    ?assertError({invalid_html, invalid_utf8, []}, zev_html:text([16#110000])),
    ?assertError({invalid_html, invalid_utf8, []}, zev_html:render({raw, [~"wrong shape"]})).

invalid_children_test() ->
    lists:foreach(fun(Value) ->
        ?assertError({invalid_html, invalid_child, [{child, 1}]}, zev_html:element(p, Value))
    end, [false, undefined, ok, 1, 1.5, #{}, {bad, ~"tuple"}, fun() -> ~"x" end,
          fun erlang:node/0, {zev_html, ~"trusted"}]),
    ?assertError({invalid_html, implicit_charlist, [{child, 1}]}, zev_html:element(p, "Hello")),
    ?assertError({invalid_html, implicit_charlist, [{child, 2}, {child, 1}]},
        zev_html:element(p, [~"ok", "Hello"])),
    ?assertError({invalid_html, improper_children, [{child, 2}]},
        zev_html:element(p, [~"ok" | bad])),
    ?assertError({invalid_html, invalid_child, [{child, 1}, {child, 1}]},
        zev_html:render({fragment, [{element, p, [], [false]}]})),
    ?assertError({invalid_html, invalid_utf8, []}, zev_html:render({text, "Hello"})),
    Callback = fun() -> self() ! unexpected_callback, ~"called" end,
    ?assertError({invalid_html, invalid_child, [{child, 1}]}, zev_html:fragment(Callback)),
    receive unexpected_callback -> ?assert(false) after 0 -> ok end.

text_only_parents_test() ->
    lists:foreach(fun(Tag) ->
        ?assertEqual(<<"<", Tag/binary, ">&lt;tag&gt;&amp;</", Tag/binary, ">">>,
            html(zev_html:element(Tag, [~"<tag>", zev_html:fragment(~"&")]))),
        ?assertError({invalid_html, {text_only, Tag}, [{child, 1}]},
            zev_html:render(zev_html:element(Tag, zev_html:raw(~"text")))),
        ?assertError({invalid_html, {text_only, Tag}, [{child, 2}]},
            zev_html:render({element, Tag, [], [{text, ~"ok"}, {element, span, [], []}]}))
    end, [~"title", ~"textarea"]),
    lists:foreach(fun(Tag) ->
        ?assertEqual(<<"<", Tag/binary, ">a < b && c > d</", Tag/binary, ">">>,
            html(zev_html:element(Tag, ~"a < b && c > d"))),
        ?assertError({invalid_html, {text_only, Tag}, [{child, 1}]},
            zev_html:render({element, Tag, [], [{raw, ~"text"}]}))
    end, raw_tags()),
    lists:foreach(fun(Tag) ->
        ?assertError({invalid_html, {unsupported_element, Tag}, []},
            zev_html:render(zev_html:element(Tag, []))),
        ?assertError({invalid_html, {unsupported_element, Tag}, [{child, 1}]},
            zev_html:render({fragment, [{element, Tag, [],
                [{element, style, [], [{text, ~"<img data-probe>"}]}]}]}))
    end, [~"plaintext", ~"noscript", ~"svg", ~"math"]).

raw_text_closing_hazards_test() ->
    lists:foreach(fun(Tag) ->
        lists:foreach(fun(Boundary) ->
            Prefix = <<"safe</", (upper(Tag))/binary>>,
            Payload = [binary:part(Prefix, 0, 6),
                       zev_html:fragment(binary:part(Prefix, 6, byte_size(Prefix) - 6)), Boundary],
            ?assertError({invalid_html, {unsafe_raw_text, Tag, closing_tag}, []},
                zev_html:render(zev_html:element(Tag, Payload))),
            ?assertError({invalid_html, {unsafe_raw_text, Tag, closing_tag}, []},
                zev_html:render({element, Tag, [], [{text, iolist_to_binary(PayloadText)}
                    || PayloadText <- [Prefix, Boundary]]}))
        end, [<<>>, ~">", ~"/", ~" ", ~"\t", ~"\r", ~"\n", ~"\f"]),
        Safe = <<"</", Tag/binary, "suffix>" >>,
        ?assertEqual(<<"<", Tag/binary, ">", Safe/binary, "</", Tag/binary, ">">>,
            html(zev_html:element(Tag, Safe))),
        Repeated = <<Safe/binary, "</", Tag/binary, ">">>,
        ?assertError({invalid_html, {unsafe_raw_text, Tag, closing_tag}, []},
            zev_html:render(zev_html:element(Tag, Repeated)))
    end, raw_tags()).

script_hazards_test() ->
    ?assertEqual(~"<script>if (a < b && c > d) run();</script>",
        html(zev_html:element(script, ~"if (a < b && c > d) run();"))),
    ?assertError({invalid_html, {unsafe_raw_text, ~"script", comment_open}, []},
        zev_html:render(zev_html:element(script, [~"<!", zev_html:fragment(~"--")] ))),
    lists:foreach(fun(Boundary) ->
        ?assertError({invalid_html, {unsafe_raw_text, ~"script", opening_tag}, []},
            zev_html:render(zev_html:element(script, [~"<Sc", ~"RiPt", Boundary])))
    end, [<<>>, ~">", ~"/", ~" ", ~"\t", ~"\r", ~"\n", ~"\f"]),
    ?assertEqual(~"<script><scripture> <!-x</script>",
        html(zev_html:element(script, ~"<scripture> <!-x"))),
    ?assertEqual(~"<style><!-- <script></style>", html(zev_html:element(style, ~"<!-- <script>"))),
    Tree = zev_html:element(script, ~"</script>"),
    ?assertEqual({element, ~"script", [], [{text, ~"</script>"}]}, Tree),
    ?assertError({invalid_html, {unsafe_raw_text, ~"script", closing_tag}, []}, zev_html:render(Tree)).

leading_newline_test() ->
    lists:foreach(fun(Tag) ->
        ?assertEqual(<<"<", Tag/binary, ">\n\ntext</", Tag/binary, ">">>,
            html(zev_html:element(Tag, [~"\r", zev_html:fragment(~"\ntext")]))),
        ?assertEqual(<<"<", Tag/binary, ">text</", Tag/binary, ">">>,
            html(zev_html:element(Tag, ~"text")))
    end, [~"pre", ~"textarea", ~"listing"]),
    ?assertEqual(~"<p>\ntext</p>", html(zev_html:element(p, ~"\ntext"))),
    ?assertEqual(~"<pre><span></span>\ntext</pre>",
        html(zev_html:element(pre, [zev_html:element(span, []), ~"\ntext"]))).

html(Tree) -> iolist_to_binary(zev_html:render(Tree)).
raw_tags() -> [~"script", ~"style", ~"iframe", ~"noembed", ~"noframes", ~"xmp"].
upper(Binary) -> << <<(case C of N when N >= $a, N =< $z -> N - 32; _ -> C end)>>
                    || <<C>> <= Binary >>.

boolean_attribute_serialization_test() ->
    Names = [allowfullscreen, async, autofocus, autoplay, checked, controls, default,
        defer, disabled, formnovalidate, inert, ismap, itemscope, loop, multiple, muted,
        nomodule, novalidate, open, playsinline, readonly, required, reversed, selected],
    lists:foreach(fun(Name) ->
        Attr = atom_to_binary(Name),
        ?assertEqual(<<"<div ", Attr/binary, "></div>">>,
            html(zev_html:element('div', #{Name => true}, []))),
        ?assertEqual(~"<div></div>", html(zev_html:element('div', #{Name => false}, [])))
    end, Names).
