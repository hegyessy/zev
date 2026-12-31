-module(zev_test_form_tests).
-include_lib("eunit/include/eunit.hrl").

selects_exact_form_and_only_enabled_hidden_fields_test() ->
    Html = ~B"""
    <form action="/other" method="post"><input type="hidden" name="csrf" value="wrong"></form>
    <form action="/save" method="post">
      <input name="csrf" type="hidden" value="token">
      <input type="hidden" name="revision" value="3">
      <input type="hidden" name="disabled" value="ignored" disabled>
      <input type="hidden" value="unnamed">
      <input type="hidden" name="">
      <input name="title" value="old title">
      <textarea name="body">old body</textarea>
      <select name="kind"><option selected>old kind</option></select>
      <button name="commit" value="save">Save</button>
    </form>
    <input type="hidden" name="outside" value="ignored">
    """,
    ?assertEqual(#{method => post, action => ~"/save",
                   fields => #{~"csrf" => ~"token", ~"revision" => ~"3"}},
                 zev_test_form:extract([Html], ~"/save")).

default_method_and_empty_value_test() ->
    ?assertEqual(#{method => get, action => ~"/search", fields => #{~"marker" => <<>>}},
                 zev_test_form:extract(~B"<form action=/search><input type=hidden name=marker></form>",
                                       ~"/search")).

normalizes_source_line_endings_test() ->
    Html = <<"<form action='/save'><input type=hidden name=csrf value='a\r\nb\rc'></form>">>,
    ?assertEqual(#{~"csrf" => <<"a\nb\nc">>},
                 maps:get(fields, zev_test_form:extract(Html, ~"/save"))),
    assert_error(unsupported_null, <<"<form action='/save'>", 0, "</form>">>).

case_quotes_entities_and_quoted_terminators_test() ->
    Html = ~B"""
    <FORM METHOD='PoSt' ACTION='/save?a=1&amp;b=2' ENCTYPE=application/x-www-form-urlencoded>
      <INPUT TYPE=HIDDEN NAME='csrf' VALUE='a>b &quot; &apos; &#65; &#x1F43A; &amp;lt;' />
      <input type=hidden name="x&amp;y" value="&lt;&gt;&nbsp;">
    </FORM>
    """,
    Form = zev_test_form:extract(Html, ~"/save?a=1&b=2"),
    ?assertEqual(post, maps:get(method, Form)),
    ?assertEqual(#{~"csrf" => ~"a>b \" ' A 🐺 &lt;", ~"x&y" => <<"<>", 194, 160>>},
                 maps:get(fields, Form)).

unrelated_attribute_entities_do_not_affect_extraction_test() ->
    Html = ~B"""
    <img alt="R&D lab" title="&copy; before">
    <form action="/other" method="R&D" enctype="&copy;">
      <input type=hidden name=csrf value="&copy;">
    </form>
    <form action="/save" method=post title="R&D &copy;">
      <img alt="R&D lab" title="&copy; inside">
      <input name="title" value="R&D &copy;">
      <input type=hidden name=disabled value="&copy;" disabled>
      <input type=hidden name=csrf value=token title="R&D &copy;">
    </form>
    <img alt="R&D lab" title="&copy; after">
    """,
    ?assertEqual(#{method => post, action => ~"/save", fields => #{~"csrf" => ~"token"}},
                 zev_test_form:extract(Html, ~"/save")).

decodes_relevant_attributes_once_test() ->
    Html = ~B"""
    <form action="/save?x=&amp;lt;" method="p&#111;st"
          enctype="application/x-www-form-urlencod&#101;d">
      <input type="hidd&#101;n" name="x&amp;lt;" value="&amp;gt;">
    </form>
    """,
    ?assertEqual(#{method => post, action => ~"/save?x=&lt;",
                   fields => #{~"x&lt;" => ~"&gt;"}},
                 zev_test_form:extract(Html, ~"/save?x=&lt;")).

ignores_comment_and_raw_text_false_matches_test() ->
    Html = ~B"""
    <!-- <form action='/save'><input type=hidden name=csrf value=comment></form> -->
    <script>const x = "<form action='/save'><input type=hidden name=csrf value=script></form>";</ScRiPt>
    <style>.x::after {content: "<form action='/save'></form>";}</style>
    <title><form action='/save'></form></title>
    <iframe><form action='/save'></form></iframe>
    <xmp><form action='/save'></form></xmp>
    <noembed><form action='/save'></form></noembed>
    <noframes><form action='/save'></form></noframes>
    <form action='/save' method=post>
      <textarea><input type=hidden name=csrf value=textarea></textarea>
      <script>let token = '<input type=hidden name=csrf value=script>';</script>
      <input type=hidden name=csrf value=real>
    </form>
    """,
    ?assertEqual(#{~"csrf" => ~"real"},
                 maps:get(fields, zev_test_form:extract(Html, ~"/save"))).

missing_and_ambiguous_form_test() ->
    assert_error(form_not_found, ~B"<form action='/save-more'></form>"),
    assert_error(ambiguous_form, ~B"<form action='/save'></form><form action='/save'></form>"),
    assert_error(ambiguous_form, ~B"<form action='/save'></form><form action='&#47;save'></form>").

malformed_form_boundaries_test() ->
    assert_error(unclosed_form, ~B"<form action='/save'><input type=hidden name=csrf value=secret>"),
    assert_error(nested_or_self_closing_form, ~B"<form action='/save'><form action='/other'></form></form>"),
    assert_error(nested_or_self_closing_form, ~B"<form action='/save'/>"),
    assert_error(unexpected_form_end, ~B"</form><form action='/save'></form>"),
    assert_error(unclosed_tag, ~B"<form action='/save'"),
    assert_error(unclosed_markup, ~B"<!-- <form action='/save'></form>"),
    assert_error(unclosed_raw_text, ~B"<script><form action='/save'></form>").

unsupported_form_configuration_test() ->
    assert_error(unsupported_raw_text, ~B"<plaintext><form action='/save'></form>"),
    assert_error(unsupported_raw_text, ~B"<noscript><form action='/save'></form></noscript>"),
    assert_error(unsupported_method, ~B"<form action='/save' method=dialog></form>"),
    assert_error(unsupported_enctype, ~B"<form action='/save' method=post enctype=multipart/form-data></form>"),
    assert_error(unsupported_disabled_fieldset, ~B"<form action='/save'><fieldset disabled><input type=hidden name=csrf value=x></fieldset></form>"),
    assert_error(unsupported_form_owner, ~B"<form action='/save'><input type=hidden name=csrf value=x form=other></form>"),
    assert_error(unsupported_form_owner, ~B"<form action='/save' id=save></form><input type=hidden name=csrf value=x form=save>"),
    assert_error(unsupported_template, ~B"<template><form action='/save'></form></template>").

duplicate_hidden_fields_and_attributes_test() ->
    assert_error(duplicate_hidden_field, ~B"<form action='/save'><input type=hidden name=csrf value=a><input type=hidden name=csrf value=b></form>"),
    assert_error(invalid_or_duplicate_attribute, ~B"<form action='/save' ACTION='/other'></form>"),
    assert_error(invalid_or_duplicate_attribute, ~B"<form action='/save'><input type=hidden name=csrf NAME=other></form>").

invalid_entity_and_body_test() ->
    assert_error(unsupported_entity, ~B"<form action='/save?x=&copy;'></form>"),
    assert_error(unsupported_entity, ~B"<form action='/save' method='&copy;'></form>"),
    assert_error(unsupported_entity, ~B"<form action='/save' enctype='&copy;'></form>"),
    assert_error(unsupported_entity, ~B"<form action='/save'><input type='&copy;'></form>"),
    assert_error(unsupported_entity, ~B"<form action='/save'><input type=hidden name='&copy;' value=token></form>"),
    assert_error(unsupported_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&copy;'></form>"),
    assert_error(invalid_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&#0;'></form>"),
    assert_error(invalid_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&#xD800;'></form>"),
    assert_error(invalid_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&#128;'></form>"),
    assert_error(unterminated_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&amp'></form>"),
    assert_error(unterminated_entity, ~B"<form action='/save'><input type=hidden name=csrf value='&#65=tail'></form>"),
    assert_error(invalid_utf8, <<255>>),
    assert_error(invalid_body, [not_iodata]),
    ?assertError({invalid_test_form, invalid_action}, zev_test_form:extract(<<>>, not_binary)).

leaves_nonreference_query_ampersand_test() ->
    Form = zev_test_form:extract(~B"<form action='/save?a=1&b=2'><input type=hidden name=x value='a&b=2'></form>",
                                 ~"/save?a=1&b=2"),
    ?assertEqual(#{~"x" => ~"a&b=2"}, maps:get(fields, Form)).

diagnostics_do_not_contain_tokens_test() ->
    try zev_test_form:extract(~B"<form action='/save'><input type=hidden name=csrf value=private_token><input type=hidden name=csrf value=other_secret></form>", ~"/save") of
        _ -> ?assert(false)
    catch error:Reason ->
        ?assertEqual({invalid_test_form, duplicate_hidden_field}, Reason)
    end.

assert_error(Reason, Body) ->
    ?assertError({invalid_test_form, Reason}, zev_test_form:extract(Body, ~"/save")).
