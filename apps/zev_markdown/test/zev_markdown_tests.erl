-module(zev_markdown_tests).
-include_lib("eunit/include/eunit.hrl").

literal_code_and_entities_test() ->
    Doc = compile(~"""
        # A *title* &euro; &amp; `&amp;`

        &trade; &rarr; &#8364; &LT;script&GT;

        ```mustache
        {{data.name}} {{> card}} &LT;
        ```

        """),
    ?assertEqual(#{title => ~"A title € & &amp;"}, maps:get(metadata, Doc)),
    Html = maps:get(html, Doc),
    contains(Html, ~"™ → € &lt;script&gt;"),
    contains(Html, <<"{{data.name}} {{&gt; card}} &amp;LT;">>),
    ?assertEqual(nomatch, binary:match(Html, <<"<script>">>)).

html_policy_test() ->
    Source = ~"""
        <details onclick="alert(1)"><summary>More</summary></details>

        Hello <member-card></member-card>.

        """,
    contains(maps:get(html, compile(Source)), <<"&lt;details">>),
    contains(maps:get(html, compile(Source)), <<"&lt;member-card&gt;">>),
    contains(maps:get(html, zev_markdown:compile(Source, #{trusted_html => true})),
        ~B'<details onclick="alert(1)">'),
    contains(maps:get(html, zev_markdown:compile(Source, #{trusted_html => true})), <<"<member-card>">>).

unsafe_urls_test_() ->
    [?_assertError(unsafe_markdown_url, compile(Source)) || Source <- [
        <<"[click](javascript:alert%281%29)">>,
        <<"[click](jav&#x61;script:alert%281%29)">>,
        <<"[click](java&NewLine;script:alert%281%29)">>,
        <<"[click](%6aavascript:alert%281%29)">>,
        <<"![image](data:text/html,hello)">>,
        <<"[click][ref]\n\n[ref]: javascript:alert%281%29\n">>,
        <<"<javascript:alert(1)>">>
    ]].

%% CommonMark keeps a % that starts no escape as text. One literal percent
%% sign in a destination must not fail the document or the collection.
stray_percent_in_destination_test() ->
    Html = fun(Source) -> string:trim(maps:get(html, compile(Source)), trailing, "\n") end,
    ?assertEqual(~B'<p><a href="/sale?label=50%25&amp;ref=1" title="50% off">Sale</a></p>',
        Html(~B'[Sale](/sale?label=50%&ref=1 "50% off")')),
    ?assertEqual(~B'<p><a href="/a%25zz">x</a></p>', Html(~"[x](/a%zz)")),
    ?assertEqual(~B'<p><img src="/chart%25zz.png" alt="Chart" /></p>', Html(~"![Chart](/chart%zz.png)")),
    ?assertEqual(~B'<p><a href="/a%25zz">x</a></p>', Html(~"[x][ref]\n\n[ref]: /a%zz\n")),
    ?assertEqual(~B'<p><a href="/a%25zz">x</a></p>', Html(~"[x](/a&percnt;zz)")),
    contains(Html(~"<https://example.com/50%off>"), ~B'href="https://example.com/50%25off"'),
    %% Escapes beside the stray % keep their meaning and are written once.
    ?assertEqual(~B'<p><a href="/a%20b/caf%C3%A9?q=%25zz#c%25">x</a></p>',
        Html(~"[x](/a%20b/caf%C3%A9?q=%zz#c%)")),
    ?assertEqual(Html(~"[x](/a%20b)"), binary:replace(Html(~"[x](/a%20b%zz)"), ~"%25zz", <<>>)),
    %% The scheme check still reads the decoded destination.
    [?assertError(unsafe_markdown_url, compile(Source)) || Source <- [
        ~"[x](javascript:alert%zz)", ~"[x](%6aavascript:alert%zz)", ~"[x](java%0Ascript:alert%zz)"]],
    with_directory(fun(Dir) ->
        ok = file:write_file(filename:join(Dir, "sale.md"), ~"# Sale\n\n[Sale](/sale?label=50%off)\n"),
        Prepared = zev_markdown:prepare(Dir, #{}),
        contains(zev_markdown:render(~"sale", #{}, Prepared), ~B'href="/sale?label=50%25off"')
    end).

%% Mork writes destinations as UTF-8 text and cannot keep other escaped bytes.
undecodable_destination_test() ->
    ?assertError({invalid_markdown_url, ~"/caf%E9"}, compile(~"[Menu](/caf%E9)")),
    ?assertError({invalid_markdown_url, ~"https://example.com/%FF"}, compile(~"<https://example.com/%FF>")),
    ?assertError({invalid_markdown_url, ~"/a%C3%zz"}, compile(~"[x](/a%C3%zz)")),
    Long = <<"/", (binary:copy(~"é", 200))/binary, "%FF">>,
    Start = <<"/", (binary:copy(~"é", 79))/binary>>,
    ?assertError({invalid_markdown_url, Start}, compile(<<"[x](", Long/binary, ")">>)),
    with_directory(fun(Dir) ->
        File = filename:join(Dir, "menu.md"),
        ok = file:write_file(File, ~"# Menu\n\n[Menu](/caf%E9)\n"),
        ?assertError({markdown_load_failed, ~"menu", File, {error, {invalid_markdown_url, ~"/caf%E9"}}},
            zev_markdown:prepare(Dir, #{}))
    end).

attribute_entities_test() ->
    Html = maps:get(html, compile(~"""
        [link](https://example.com "&QUOT; onmouseover=&QUOT;bad")

        ![&LT;image&GT;](image.png)

        """)),
    contains(Html, ~B'title="&quot; onmouseover=&quot;bad"'),
    contains(Html, ~B'alt="&lt;image&gt;"').

named_reference_coverage_test() ->
    %% Test-only use of the pinned parser's table. A dependency upgrade
    %% that changes this representation must update the coverage too.
    Entities = mork@internal@entities:new(),
    ?assert(map_size(Entities) > 2000),
    Names = lists:sort(maps:keys(Entities)),
    Source = iolist_to_binary(lists:join(~"|", [[~"&", N, ~";"] || N <- Names])),
    Expected = iolist_to_binary(lists:join(~"|", [escaped(maps:get(N, Entities)) || N <- Names])),
    #{html := Html} = compile(Source),
    ?assertEqual(<<"<p>", Expected/binary, "</p>\n">>, Html),
    %% Every reference that can produce a delimiter also needs
    %% attribute coverage. Literal code is covered separately.
    [begin
        #{html := Link} = compile(<<"[read](guide \"&", Name/binary, ";\")">>),
        contains(Link, <<"title=\"", (escaped(Value))/binary, "\"">>)
    end || Name := Value <- Entities, escaped(Value) =/= Value].

escaped(Value) ->
    lists:foldl(fun({Raw, Safe}, Acc) -> binary:replace(Acc, Raw, Safe, [global]) end,
        Value, [{~"&", ~"&amp;"}, {~"<", ~"&lt;"}, {~">", ~"&gt;"}, {<<34>>, ~"&quot;"}]).

quoted_references_test() ->
    %% Compare the parser's literal spelling in text, heading and attribute
    %% positions. It handles backslash pairs before rendering each text node.
    lists:foreach(fun(N) ->
        Prefix = binary:copy(<<92>>, N),
        Text = iolist_to_binary(lists:join(~" ", [[Prefix, Ref] || Ref <- [~"&LT;", ~"&nvlt;", ~"&amp;"]])),
        Src = <<"# ", Text/binary, "\n\n[read](guide \"", Text/binary, "\")\n\n", Text/binary>>,
        #{html := Html, metadata := #{title := Title}} = compile(Src),
        Normal = re:replace(Html, ~B'<h1 id="[^"]*">', ~"<h1>", [{return, binary}]),
        ?assertEqual(mork:to_html(mork:parse(Src)), Normal),
        ?assertEqual(iolist_to_binary([binary:copy(<<92>>, (N-1) div 2), ~"&LT; ",
            binary:copy(<<92>>, (N-1) div 2), ~"&nvlt; ",
            binary:copy(<<92>>, (N-1) div 2), ~"&amp;"]), Title),
        contains(Html, ~"&amp;LT;"),
        contains(Html, ~"&amp;nvlt;"),
        contains(Html, ~"&amp;amp;")
    end, [1, 2, 3, 4]).

quoted_reference_positions_test() ->
    %% Exercise each serializer separately from the ordinary text policy.
    %% The number of literal tag and attribute delimiters must also match
    %% the same document with a simple word in every position.
    Control = mork:to_html(mork:parse(positions(~"word"))),
    lists:foreach(fun(N) ->
        lists:foreach(fun(Entity) ->
            Text = <<(binary:copy(<<92>>, N))/binary, Entity/binary>>,
            Src = positions(Text),
            #{html := Html} = compile(Src),
            ?assertEqual(mork:to_html(mork:parse(Src)), Html),
            [?assertEqual(length(binary:matches(Control, Char)), length(binary:matches(Html, Char)))
                || Char <- [~"<", ~">", <<34>>]]
        end, [~"&LT;", ~"&GT;", ~"&QUOT;", ~"&AMP;", ~"&amp;", ~"&nvlt;", ~"&nvgt;"])
    end, [1, 2, 3, 4]).

positions(Text) ->
    <<"[read](/guide/", Text/binary, ") ![", Text/binary, "](/image/", Text/binary,
        ") <https://example.org/", Text/binary, ">\n\n```", Text/binary, "\ncontent\n```\n">>.

single_decoding_test() ->
    #{metadata := #{title := Title}} = compile(~B'# \&amp; &amp;lt; &lt; &unknown; &#97; \"'),
    ?assertEqual(~B'&amp; &lt; < &unknown; a "', Title).

combining_reference_test() ->
    #{html := Html, metadata := Meta} = compile(~"""
        # &nvlt; &nvgt;

        [read](guide "&nvlt; &nvgt;") and `&nvlt;` and \&nvgt;
        """),
    ?assertEqual(<<"<", 16#20D2/utf8, " >", 16#20D2/utf8>>, maps:get(title, Meta)),
    contains(Html, <<"title=\"&lt;", 16#20D2/utf8, " &gt;", 16#20D2/utf8, "\"">>),
    contains(Html, ~"<code>&amp;nvlt;</code> and &amp;nvgt;").

many_links_test() ->
    with_directory(fun(Dir) ->
        File = filename:join(Dir, "links.md"),
        Line = ~"[guide](/read?a=1&amp;b=2)\n",
        ok = file:write_file(File, binary:copy(Line, 4000)),
        Prepared = zev_markdown:prepare(Dir, #{}),
        Html = zev_markdown:render(~"links", #{}, Prepared),
        ?assertEqual(4000, length(binary:matches(Html, ~B'<a href="/read?a=1&amp;b=2">')))
    end).

heading_ids_test() ->
    Html = maps:get(html, compile(~"""
        # A *title*

        ## Café

        ## Café

        ## ???

        ## Old title {#legacy}

        """)),
    [contains(Html, <<"id=\"", Id/binary, "\"">>) ||
        Id <- [<<"a-title">>, ~"café", ~"café-1", <<"section">>, <<"legacy">>]],
    ?assertError({duplicate_heading_id, <<"same">>},
        compile(<<"# One {#same}\n\n## Two {#same}\n">>)).

features_test() ->
    Html = maps:get(html, compile(~"""
        | Name | Role |
        | --- | --- |
        | Ada | Editor |

        > Quote

        - First
        - Second

        **Strong** and *emphasis*.

        A note[^a].

        [^a]: Literal footnote.

        """)),
    [contains(Html, Tag) || Tag <- [<<"<table>">>, <<"<blockquote>">>, <<"<ul>">>,
        <<"<strong>Strong</strong>">>, <<"<em>emphasis</em>">>]],
    ?assertEqual(nomatch, binary:match(Html, <<"class=\"footnotes\"">>)),
    ?assertEqual(#{}, maps:get(metadata, compile(<<"> # Nested heading\n\n## Subheading\n">>))).

bounded_compile_test() ->
    Large = binary:copy(~"x", 1024 * 1024 + 1),
    ?assertError(markdown_size_limit, compile(Large)),
    ?assertError(markdown_size_limit, zev_markdown:compile(~"ok",
        #{frontmatter => fun(_) -> {#{}, Large} end})),
    ?assertError(invalid_markdown_utf8, zev_markdown:compile(~"ok",
        #{frontmatter => fun(_) -> {#{}, <<255>>} end})),
    with_directory(fun(Dir) ->
        File = filename:join(Dir, "draft.md"),
        lists:foreach(fun(Bad) ->
            ?assertError(invalid_markdown_utf8, compile(Bad)),
            ok = file:write_file(File, Bad),
            ?assertError({markdown_load_failed, ~"draft", File, invalid_markdown_utf8},
                zev_markdown:prepare(Dir, #{}))
        end, [<<255, "private tail">>, <<226, 130>>])
    end).

worker_deadline_test_() -> {timeout, 10, fun() ->
    Parent = self(),
    Pause = fun(_) -> Parent ! {started, self()}, receive resume -> {#{}, ~"late"} end end,
    ?assertError(markdown_parse_timeout, zev_markdown:compile(~"page", #{frontmatter => Pause})),
    receive {started, Pid} -> ?assertNot(is_process_alive(Pid))
    after 100 -> error(no_worker) end
end}.

%% A caller that is killed while a document compiles must not leave the
%% worker running.
worker_stops_with_its_caller_test() ->
    Test = self(),
    Busy = fun(_) -> Test ! {worker, self()}, receive after infinity -> ok end end,
    Caller = spawn(fun() -> zev_markdown:compile(~"page", #{frontmatter => Busy}) end),
    Worker = receive {worker, Pid} -> Pid after 1000 -> error(no_worker) end,
    Monitor = monitor(process, Worker),
    exit(Caller, kill),
    receive {'DOWN', Monitor, process, Worker, _} -> ok
    after 1000 -> exit(Worker, kill), error(worker_outlived_its_caller) end.

%% A failed worker is an error in the caller, never an exit signal to it.
worker_failures_return_as_errors_test() ->
    Outcomes = fun() ->
        [try zev_markdown:compile(~"page", #{frontmatter => Parse}) catch Class:Reason -> {Class, Reason} end ||
            Parse <- [
                fun(_) -> {#{}, ~"# Page\n"} end,
                fun(_) -> error(boom) end,
                fun(_) -> exit(stop) end,
                fun(_) -> throw(stop) end,
                fun(_) -> exit(self(), kill) end]]
    end,
    Expected = [#{html => ~"<h1 id=\"page\">Page</h1>\n", metadata => #{title => ~"Page"}},
        {error, boom}, {exit, stop}, {throw, stop}, {error, {markdown_worker_failed, killed}}],
    %% The caller is told in the same way whether or not it traps exits, and
    %% finds nothing else in its mailbox.
    [begin
        {Caller, Monitor} = spawn_monitor(fun() ->
            process_flag(trap_exit, Trap),
            Result = Outcomes(),
            exit({Result, process_info(self(), messages)})
        end),
        receive {'DOWN', Monitor, process, Caller, Exit} ->
            ?assertEqual({Expected, {messages, []}}, Exit)
        end
     end || Trap <- [false, true]].

loaded_files_and_limits_test() ->
    with_directory(fun(Dir) ->
        File = filename:join(Dir, "article.md"),
        ok = file:write_file(File, <<"# Before\n">>),
        ok = file:write_file(filename:join(Dir, ".hidden.md"), <<"hidden">>),
        ok = file:make_symlink(File, filename:join(Dir, "alias.md")),
        Old = zev_markdown:prepare(Dir, #{}),
        ?assertEqual(#{title => <<"Before">>}, zev_markdown:metadata(<<"article">>, Old)),
        ?assertError({unknown_template, <<"alias">>}, zev_markdown:render(<<"alias">>, #{}, Old)),
        ?assertError({unknown_template, <<"../article">>}, zev_markdown:render(<<"../article">>, #{}, Old)),
        ok = file:write_file(File, <<"# After\n">>),
        contains(zev_markdown:render(<<"article">>, #{data => #{title => <<"visitor">>}}, Old), <<"Before">>),
        New = zev_markdown:prepare(Dir, #{}),
        contains(zev_markdown:render(<<"article">>, #{}, New), <<"After">>),
        ok = file:write_file(File, binary:copy(<<"x">>, 1024 * 1024 + 1)),
        ?assertError({markdown_load_failed, <<"article">>, File, markdown_size_limit},
            zev_markdown:prepare(Dir, #{}))
    end).

with_directory(Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-markdown-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Dir),
    try Fun(Dir) after file:del_dir_r(Dir) end.

compile(Source) -> zev_markdown:compile(Source, #{}).
contains(Html, Text) -> ?assertNotEqual(nomatch, binary:match(Html, Text)).

custom_frontmatter_parser_test() ->
    Parse = fun(<<"source">>) -> {#{<<"title">> => <<"Override">>, <<"draft">> => false,
        <<"author">> => <<"Ada">>}, <<"# Heading\n\n{{literal}}">>} end,
    #{metadata := Meta, html := Html} = zev_markdown:compile(<<"source">>, #{frontmatter => Parse}),
    ?assertEqual(<<"Override">>, maps:get(title, Meta)),
    ?assertEqual(<<"Ada">>, maps:get(<<"author">>, maps:get(frontmatter, Meta))),
    contains(Html, <<"{{literal}}">>),
    ?assertError({invalid_frontmatter_field, draft}, zev_markdown:compile(<<>>,
        #{frontmatter => fun(_) -> {#{<<"draft">> => <<"false">>}, <<>>} end})).

presentation_frontmatter_test() ->
    Fields = #{~"layout" => ~"feature", ~"styles" => [~"post.css"], ~"date" => ~"2026-10-01"},
    #{metadata := Meta} = zev_markdown:compile(<<>>, #{frontmatter => fun(_) -> {Fields, <<>>} end}),
    ?assertMatch(#{layout := ~"feature", styles := [~"post.css"], date := ~"2026-10-01", frontmatter := Fields}, Meta),
    [ ?assertError({invalid_frontmatter_field, Key}, zev_markdown:compile(<<>>,
        #{frontmatter => fun(_) -> {#{atom_to_binary(Key) => Value}, <<>>} end})) ||
        {Key, Value} <- [{layout, false}, {styles, ~"post.css"}, {styles, [false]}]].

linkify_opt_in_test() ->
    Source = ~"See https://example.com.",
    Default = compile(Source),
    ?assertEqual(~"<p>See https://example.com.</p>\n", maps:get(html, Default)),
    ?assertEqual(Default, zev_markdown:compile(Source, #{linkify => false})),
    Expected = ~"""
        <p>See <a href="https://example.com">https://example.com</a>.</p>

        """,
    ?assertEqual(Expected, linkified(Source)),
    ?assertError({invalid_option, markdown, linkify, expected_boolean}, zev_markdown:compile(Source, #{linkify => yes})),
    with_directory(fun(Dir) ->
        ?assertError({invalid_option, markdown, linkify, expected_boolean}, zev_markdown:prepare(Dir, #{linkify => 1})),
        ok = file:write_file(filename:join(Dir, "guide.md"), Source),
        Prepared = zev_markdown:prepare(Dir, #{linkify => true}),
        ?assertEqual(Expected, zev_markdown:render(~"guide", #{}, Prepared))
    end).

linkify_punctuation_and_escaping_test() ->
    Html = linkified(~"""
        Go (https://docs.example:8080/café_(v2)?a=1&b=2#résumé), or http://www.example.com!

        https://example.com/?q=&QUOT;bad&QUOT;. https://example.com/a%20b
        """),
    ?assertEqual(~"""
        <p>Go (<a href="https://docs.example:8080/caf%C3%A9_(v2)?a=1&amp;b=2#r%C3%A9sum%C3%A9">https://docs.example:8080/café_(v2)?a=1&amp;b=2#résumé</a>), or <a href="http://www.example.com">http://www.example.com</a>!</p>
        <p><a href="https://example.com/?q=%22bad%22">https://example.com/?q=&quot;bad&quot;</a>. <a href="https://example.com/a%20b">https://example.com/a%20b</a></p>

        """, Html).

linkify_preserves_encoded_delimiters_test() ->
    Source = ~"https://example.com/a%2Fb?name=a%26b&empty=",
    contains(linkified(Source), ~B'href="https://example.com/a%2Fb?name=a%26b&amp;empty="').

linkify_never_truncates_paths_test() ->
    Source = ~"""
        https://example.com/path/__init__.py
        https://example.com/users/{id}
        https://example.com/?filter[name]=x
        """,
    ?assertEqual(maps:get(html, compile(Source)), linkified(Source)),
    contains(linkified(~"https://example.com/Rubik's_Cube"), ~B'href="https://example.com/Rubik&#39;s_Cube"'),
    contains(linkified(~"https://example.com/?q=one&exact; then continue."), ~"exact</a>; then"),
    ?assertEqual(~"<p>https://literal.example</p>\n", linkified(~"https&#58;//literal.example")).

linkify_plain_text_only_test() ->
    Source = ~"""
        `https://code.example` \https://literal.example \<https://literal.example\>

        ```
        https://fence.example
        ```

        [https://label.example](https://target.example "https://title.example")
        ![https://alt.example](https://image.example)
        [**https://label.example**][ref] and <https://angle.example>.

        [ref]: https://destination.example
        """,
    ?assertEqual(maps:get(html, compile(Source)), linkified(Source)).

linkify_unsupported_and_malformed_test() ->
    Source = ~"""
        www.example.com me@example.com mailto:me@example.com ftp://example.com
        javascript:alert(1) data:text/html,hello prehttps://example.com
        https:// https:///missing https://.example https://bad..example
        https://-bad.example http://localhost https://例子.测试
        https://bad.example:port https://bad.example:99999 https://bad.example/a(b
        https://bad.example/%XX https://bad.example/%FF https://bad.example/%2
        """,
    ?assertEqual(maps:get(html, compile(Source)), linkified(Source)),
    ?assertError(unsafe_markdown_url, linkified(~"[bad](javascript:alert%281%29)")).

linkify_trusted_html_test() ->
    Source = ~"""
        <a href="/existing">

        https://inside.example

        </a>

        Also <a href="/"> https://inline.example </a> and https://outside.example.
        """,
    Trusted = #{trusted_html => true},
    ?assertEqual(zev_markdown:compile(Source, Trusted),
        zev_markdown:compile(Source, Trusted#{linkify => true})),
    contains(linkified(Source), ~B'&lt;a href=&quot;/existing&quot;&gt;'),
    #{html := Html} = zev_markdown:compile(~"https://outside.example", Trusted#{linkify => true}),
    contains(Html, ~B'<a href="https://outside.example">').

linkify_structure_test() ->
    Source = ~"""
        # See https://example.com/a_b

        > **https://example.com/quoted**

        | Name |
        | --- |
        | https://example.com/table |
        """,
    #{metadata := Meta, html := Html} = zev_markdown:compile(Source, #{linkify => true}),
    Default = compile(Source),
    ?assertEqual(maps:get(metadata, Default), Meta),
    ?assertEqual(hd(binary:split(maps:get(html, Default), ~">")), hd(binary:split(Html, ~">"))),
    contains(Html, ~B'<a href="https://example.com/a_b">'),
    contains(Html, ~B'<strong><a href="https://example.com/quoted">'),
    contains(Html, ~B'<a href="https://example.com/table">').

linkified(Source) -> maps:get(html, zev_markdown:compile(Source, #{linkify => true})).

configuration_reasons_test() ->
    lists:foreach(fun({Options, Key, Reason}) ->
        ?assertError({invalid_option, markdown, Key, Reason}, zev_markdown:compile(~"text", Options)),
        ?assertError({invalid_option, markdown, Key, Reason}, zev_markdown:prepare("unused", Options))
    end, [{[], options, expected_map}, {#{wrong => 1}, options, {unknown_keys, [wrong]}},
          {#{trusted_html => 1}, trusted_html, expected_boolean},
          {#{frontmatter => true}, frontmatter, expected_false_or_decoder}]).
