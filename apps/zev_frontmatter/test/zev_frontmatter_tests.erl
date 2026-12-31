-module(zev_frontmatter_tests).
-include_lib("eunit/include/eunit.hrl").

source_boundaries_test() ->
    Source = <<"# Article\n\n---\nNot front matter\n">>,
    ?assertEqual({#{}, Source}, zev_frontmatter:parse(Source)),
    ?assertEqual({#{}, <<"# Body\n">>}, zev_frontmatter:parse(<<"---\n---\n# Body\n">>)),
    ?assertEqual({#{<<"title">> => <<"Café"/utf8>>}, <<"# Body\r\n">>},
        zev_frontmatter:parse(<<239,187,191,"---\r\ntitle: Café\r\n---\r\n# Body\r\n"/utf8>>)),
    ?assertError(frontmatter_missing_delimiter, zev_frontmatter:parse(<<"---\ntitle: Missing\n">>)).

yaml_values_test() ->
    {Meta, <<"body">>} = zev_frontmatter:parse(~"""
        ---
        title: 'A: title'
        draft: false
        date: 2026-10-04
        tags: [erlang, design]
        author: {name: Ada}
        summary: |
          Two lines
          of prose
        count: 4
        legacy: yes
        empty: null
        ---
        body
        """),
    ?assertEqual(false, maps:get(<<"draft">>, Meta)),
    ?assertEqual(<<"2026-10-04">>, maps:get(<<"date">>, Meta)),
    ?assertEqual([<<"erlang">>, <<"design">>], maps:get(<<"tags">>, Meta)),
    ?assertEqual(#{<<"name">> => <<"Ada">>}, maps:get(<<"author">>, Meta)),
    ?assertEqual(<<"Two lines\nof prose\n">>, maps:get(<<"summary">>, Meta)),
    ?assertEqual(<<"yes">>, maps:get(<<"legacy">>, Meta)),
    ?assertEqual(null, maps:get(<<"empty">>, Meta)).

invalid_yaml_test() ->
    ?assertError({frontmatter_decode_failed, {error, {duplicate_frontmatter_key, <<"title">>, 3}}},
        zev_frontmatter:parse(<<"---\ntitle: One\ntitle: Two\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_expected_mapping}},
        zev_frontmatter:parse(<<"---\n- not a mapping\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_expected_text_key}},
        zev_frontmatter:parse(<<"---\n1: number key\n---\n">>)),
    ?assertException(error, {frontmatter_decode_failed, {error, {invalid_yaml, _, _, _}}},
        zev_frontmatter:parse(<<"---\ntitle: [unfinished\n---\n">>)),
    ?assertException(error, {frontmatter_decode_failed, _},
        zev_frontmatter:parse(<<"---\nvalue: !<tag:yaml.org,2002:erlang/atom> never_make_this_atom\n---\n">>)).

bounded_input_and_custom_decoder_test() ->
    Huge = binary:copy(<<"a">>, 65537),
    ?assertError(frontmatter_size_limit, zev_frontmatter:parse(<<"---\n", Huge/binary, "\n---\n">>)),
    Parse = fun(<<"title: mine\n">>) -> #{<<"title">> => <<"Custom">>} end,
    ?assertEqual({#{<<"title">> => <<"Custom">>}, <<"body">>},
        zev_frontmatter:parse(<<"---\ntitle: mine\n---\nbody">>, Parse)).

metadata_names_and_depth_test() ->
    Key = <<"custom-key-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    {Map, _} = zev_frontmatter:parse(<<"---\n", Key/binary, ": text\n---\n">>),
    ?assertEqual(<<"text">>, maps:get(Key, Map)),
    ?assertError(badarg, binary_to_existing_atom(Key)),
    Nested = iolist_to_binary([binary:copy(<<"{x: ">>, 18), <<"value">>, binary:copy(<<"}">>, 18)]),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_depth_limit}},
        zev_frontmatter:parse(<<"---\n", Nested/binary, "\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, {duplicate_frontmatter_key, <<"name">>, 2}}},
        zev_frontmatter:parse(<<"---\nauthor: {name: Ada, name: Bob}\n---\n">>)).
