-module(zev_tool_html_tests).
-include_lib("eunit/include/eunit.hrl").

input_attributes_and_entities_test() ->
    ?assertEqual(<<"a&b">>, zev_tool_html:input(
        <<"<form><input value='ignored' name='other'>"
          "<input value='a&amp;b' type=hidden name=csrf></form>">>, <<"csrf">>)).

input_must_be_unique_and_nonempty_test() ->
    [?assertError({expected_one_input, <<"csrf">>, _}, zev_tool_html:input(Html, <<"csrf">>)) ||
        Html <- [<<"<form></form>">>, <<"<input name=csrf value=''>">>,
            <<"<input name=csrf value=a><input name=csrf value=b>">>]].

fields_preserve_empty_values_and_document_order_test() ->
    ?assertEqual([{<<"name">>, <<"<Ada>">>}, {<<"note">>, <<>>}, {<<"active">>, <<"false">>},
        {<<"active">>, <<"true">>}], zev_tool_html:fields(
        <<"<input value='&lt;Ada&gt;' name=name><input name=note value=''>"
          "<input name=active value=false><input value=true name=active>">>)).

pagination_links_decode_entities_test() ->
    ?assertEqual([{<<"next">>, <<"/members?after=a&limit=2">>}, {<<"prev">>, <<"/members">>}],
        zev_tool_html:links(<<"<a href='/members?after=a&amp;limit=2' rel=next>Next</a>"
            "<a href='/other' rel=other>Other</a><a rel=prev href=/members>Previous</a>">>)).
