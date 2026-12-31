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

attribute_entities_test() ->
    Html = maps:get(html, compile(~"""
        [link](https://example.com "&QUOT; onmouseover=&QUOT;bad")

        ![&LT;image&GT;](image.png)

        """)),
    contains(Html, ~B'title="&quot; onmouseover=&quot;bad"'),
    contains(Html, ~B'alt="&lt;image&gt;"').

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
    ?assertError(invalid_linkify, zev_markdown:compile(Source, #{linkify => yes})),
    with_directory(fun(Dir) ->
        ?assertError(invalid_linkify, zev_markdown:prepare(Dir, #{linkify => 1})),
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
