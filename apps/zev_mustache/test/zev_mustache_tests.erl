-module(zev_mustache_tests).
-include_lib("eunit/include/eunit.hrl").

escape_and_content_slot_test() ->
    Templates = #{templates => #{<<"layout">> =>
        bbmustache:parse_binary(<<"<title>{{data.title}}</title><main>{{{content}}}</main>">>)}},
    Ctx = #{data => #{title => <<"<script>\"'&">>}, state => #{}, content => fragment()},
    Body = zev_mustache:render(<<"layout">>, Ctx, Templates),
    ?assertEqual(<<"<title>&lt;script&gt;&quot;&#39;&amp;</title><main><b>safe</b></main>">>, Body),
    ?assertError(expected_rendered_content,
        zev_mustache:render(<<"layout">>, Ctx#{content => <<"untrusted">>}, Templates)).

fragment() ->
    Options = #{templates => #{<<"fragment">> => bbmustache:parse_binary(<<"<b>safe</b>">>)}},
    Ctx = #{view => #{engine => mustache, engines => #{mustache => {zev_mustache, Options}}}},
    zev_view:fragment(Ctx, <<"fragment">>).

asset_section_test() ->
    Templates = #{templates => #{~"test" => bbmustache:parse_binary(
        ~"<img src=\"{{#asset}}images/photo.png{{/asset}}\">{{head}}")}},
    Ctx = #{assets => #{urls => #{~"images/photo.png" => ~"/nested/assets/photo.png?a=1&b=2"}},
        head => fragment()},
    ?assertEqual(~"<img src=\"/nested/assets/photo.png?a=1&amp;b=2\"><b>safe</b>",
        zev_mustache:render(~"test", Ctx, Templates)),
    ?assertError({unknown_asset, ~"images/photo.png"},
        zev_mustache:render(~"test", #{}, Templates)),
    ?assertError(expected_rendered_content,
        zev_mustache:render(~"test", Ctx#{head => ~"<script>untrusted</script>"}, Templates)).

asset_binding_override_test() ->
    Templates = #{templates => #{~"test" => bbmustache:parse_binary(
        ~"{{assets.urls.logo}}|{{#asset}}logo{{/asset}}")}},
    Assets = #{urls => #{~"logo" => ~"/a&b"}},
    Other = #{urls => #{~"logo" => ~"/c&d"}},
    Bound = zev_mustache:with_assets(Templates, Assets),
    Render = fun(Map, Options) -> zev_mustache:render(~"test", #{assets => Map}, Options) end,
    ?assertEqual(~"/a&amp;b|/a&amp;b", Render(Assets, Bound)),
    ?assertEqual(~"/c&amp;d|/c&amp;d", Render(Other, Bound)),
    ?assertEqual(Render(Other, Templates), Render(Other, Bound)),
    Bad = #{urls => #{~"logo" => fun(_, _) -> error(called) end}},
    ?assertError(template_lambdas_not_supported, Render(Bad, Templates)),
    ?assertError(template_lambdas_not_supported, Render(Bad, Bound)).

live_slots_are_lazy_test() ->
    Date = fun(#{state := #{book := Id}}) -> [~"<i>", Id, ~"</i>"] end,
    Slots = #{~"date" => Date},
    Ctx = #{zev_live => Slots, state => #{book => ~"7"}},
    Render = fun(Source, Context) ->
        zev_mustache:render(~"test", Context,
            #{templates => #{~"test" => bbmustache:parse_binary(Source)}})
    end,
    ?assertEqual(~"<i>7</i>", Render(~"{{{live}}}", Ctx)),
    ?assertEqual(~"<i>7</i>", Render(~"{{{live.date}}}", Ctx)),
    Pair = Ctx#{zev_live => Slots#{~"notes" => fun(_) -> error(unused_preview) end}},
    ?assertEqual(~"<i>7</i>", Render(~"{{#data.notes}}{{{live.notes}}}{{/data.notes}}{{{live.date}}}", Pair)),
    ?assertError(live_component_id_required, Render(~"{{{live}}}", Pair)),
    ?assertEqual(~"still ordinary", Render(~"still ordinary{{{live}}}", #{})),
    ?assertError(template_lambdas_not_supported, Render(~"{{{data.live}}}", #{
        data => #{live => #{preview => fun() -> ~"<b>forged</b>" end}}
    })).

proplist_values_cannot_introduce_callbacks_test() ->
    Marker = #{preview => fun() -> ~"<i>unexpected</i>" end},
    Props = [{~"item", Marker}],
    ?assertError(template_lambdas_not_supported, render_source(~"{{{data.item}}}", Props)),
    ?assertError(template_lambdas_not_supported, render_source(~"{{#data.item}}text{{/data.item}}",
        [{~"item", fun(_, _) -> ~"unexpected" end}])),
    %% A plain property list still supports tagged content and escaping.
    ?assertEqual(~"&lt;name&gt; <b>safe</b>", render_source(~"{{data.name}} {{{data.html}}}",
        [{~"name", ~"<name>"}, {~"html", fragment()}])).

template_path_validation_test() ->
    ?assertError({invalid_template_name, <<"../secret">>},
        zev_mustache:load(".", [<<"../secret">>])).

explicit_fragment_inputs_test() ->
    Source = <<"{{data.secret}}|{{content}}|{{state.site}}|{{params.id}}|{{assets.css}}|"
        "{{data.label}}|{{{data.label}}}|{{&data.label}}|{{data.article}}|{{data.content}}">>,
    Options = #{templates => #{<<"card">> => bbmustache:parse_binary(Source)}},
    Ctx = #{data => #{secret => <<"parent data">>}, content => fragment(),
        state => #{site => <<"shared">>}, params => #{id => 42}, assets => #{css => <<"app.css">>},
        view => #{engine => mustache, engines => #{mustache => {zev_mustache, Options}}}},
    Inputs = #{label => <<"<img>">>, article => fragment(), content => maps:get(content, Ctx)},
    ?assertEqual(<<"||shared|42|app.css|&lt;img&gt;|&lt;img&gt;|&lt;img&gt;|<b>safe</b>|<b>safe</b>">>,
        iolist_to_binary(zev_view:content(zev_view:fragment(Ctx, <<"card">>, Inputs, #{})))),
    %% Existing fragment/3 still inherits both page data and layout content.
    ?assertEqual(<<"parent data|<b>safe</b>|shared|42|app.css|||||">>,
        iolist_to_binary(zev_view:content(zev_view:fragment(Ctx, <<"card">>, #{})))).

all_variable_syntaxes_escape_text_test_() ->
    [?_assertEqual(Expected, values(Value)) || {Value, Expected} <- [
        {<<"<b>&\"'">>, <<"&lt;b&gt;&amp;&quot;&#39;|&lt;b&gt;&amp;&quot;&#39;|&lt;b&gt;&amp;&quot;&#39;">>},
        {"<b>", <<"&lt;b&gt;|&lt;b&gt;|&lt;b&gt;">>},
        {false, <<"false|false|false">>}, {42, <<"42|42|42">>},
        {1.25, <<"1.25|1.25|1.25">>}, {null, <<"||">>}, {nil, <<"||">>},
        {fragment(), <<"<b>safe</b>|<b>safe</b>|<b>safe</b>">>}
    ]].

values(Value) ->
    render_source(<<"{{data.value}}|{{{data.value}}}|{{&data.value}}">>, #{value => Value}).

sections_keep_original_types_test() ->
    ?assertEqual(<<"&lt;Ada&gt; &amp;Bob empty">>, render_source(
        <<"{{#data.items}}{{name}} {{/data.items}}{{#data.absent}}wrong{{/data.absent}}"
          "{{^data.absent}}empty{{/data.absent}}">>,
        #{items => [#{name => <<"<Ada>">>}, #{name => <<"&Bob">>}], absent => false})).

lambdas_rejected_test() ->
    ?assertError(template_lambdas_not_supported, render_source(
        <<"{{#data.value}}example{{/data.value}}">>,
        #{value => fun(_, _) -> <<"<script>bad()</script>">> end})).

render_source(Source, Data) ->
    zev_mustache:render(<<"test">>, #{data => Data},
        #{templates => #{<<"test">> => bbmustache:parse_binary(Source)}}).
