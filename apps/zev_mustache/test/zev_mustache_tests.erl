-module(zev_mustache_tests).
-include_lib("eunit/include/eunit.hrl").

trailing_newline_name_test() ->
    Name = ~"nested/page\n",
    ?assertError({invalid_template_name, Name}, zev_mustache:load(".", [Name])).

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
    Rejected = {template_lambdas_not_supported, [assets, urls, ~"logo"]},
    ?assertError(Rejected, Render(Bad, Templates)),
    ?assertError(Rejected, Render(Bad, Bound)),
    ?assertError(Rejected, Render(Bad, zev_mustache:with_assets(Templates, Bad))).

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
    %% Page data named like a slot stays ordinary data: a map cannot be shown,
    %% and the function inside is rejected, never called.
    Forged = #{data => #{live => #{preview => fun() -> ~"<b>forged</b>" end}}},
    ?assertError(unsupported_term, Render(~"{{{data.live}}}", Forged)),
    ?assertError({template_lambdas_not_supported, [data, live, preview]},
        Render(~"{{{data.live.preview}}}", Forged)).

proplist_values_cannot_introduce_callbacks_test() ->
    Marker = #{preview => fun() -> ~"<i>unexpected</i>" end},
    Props = [{~"item", Marker}],
    ?assertError(unsupported_term, render_source(~"{{{data.item}}}", Props)),
    ?assertError({template_lambdas_not_supported, [data, 1, ~"item", preview]},
        render_source(~"{{{data.item.preview}}}", Props)),
    ?assertError({template_lambdas_not_supported, [data, 1, ~"item"]},
        render_source(~"{{#data.item}}text{{/data.item}}",
            [{~"item", fun(_, _) -> ~"unexpected" end}])),
    %% A plain property list still supports tagged content and escaping.
    ?assertEqual(~"&lt;name&gt; <b>safe</b>", render_source(~"{{data.name}} {{{data.html}}}",
        [{~"name", ~"<name>"}, {~"html", fragment()}])).

template_path_validation_test() ->
    ?assertError({invalid_template_name, <<"../secret">>},
        zev_mustache:load(".", [<<"../secret">>])).

%% A template that cannot be loaded is named, whichever template includes it.
load_errors_name_the_template_test() ->
    with_templates(#{
        "page" => ~"<ul>{{#data.items}}{{> rows/item}}{{/data.items}}</ul>",
        "rows/item" => ~"<li>{{name}}</li>",
        "unclosed" => ~"{{#data.items}}{{name}}",
        "uses_unclosed" => ~"{{> unclosed}}",
        "crossed" => ~"{{#data.a}}{{#data.b}}{{/data.a}}{{/data.b}}",
        "stray" => ~"text{{/data.a}}",
        "half_tag" => ~"Hello {{data.name",
        "delimiters" => ~"{{=<% %>}}",
        "orphan" => ~"{{> rows/missing}}",
        "uses_orphan" => ~"{{> orphan}}"
    }, fun(Dir) ->
        Good = [~"page", ~"rows/item"],
        Loaded = zev_mustache:load(Dir, Good),
        ?assertEqual(lists:sort(Good), lists:sort(zev_mustache:templates(Loaded))),
        ?assertEqual(~"<ul><li>Ada</li></ul>", zev_mustache:render(~"page",
            #{data => #{items => [#{name => ~"Ada"}]}}, Loaded)),
        ?assertError({template_file, ~"absent", enoent}, zev_mustache:load(Dir, [~"absent"])),
        Unclosed = {invalid_template, ~"unclosed", {unclosed_section, ~"data.items"}},
        ?assertError(Unclosed, zev_mustache:load(Dir, [~"unclosed"])),
        %% The including template sorts first and is still not the one named.
        ?assertError(Unclosed, zev_mustache:load(Dir, [~"uses_unclosed", ~"unclosed"])),
        ?assertError({invalid_template, ~"crossed", {unexpected_section_end, ~"data.a"}},
            zev_mustache:load(Dir, [~"crossed"])),
        ?assertError({invalid_template, ~"stray", {unexpected_section_end, ~"data.a"}},
            zev_mustache:load(Dir, [~"stray"])),
        ?assertError({invalid_template, ~"half_tag", unclosed_tag},
            zev_mustache:load(Dir, [~"half_tag"])),
        ?assertError({invalid_template, ~"delimiters", invalid_delimiters},
            zev_mustache:load(Dir, [~"delimiters"])),
        Orphan = {invalid_template, ~"orphan", {missing_partial, ~"rows/missing"}},
        ?assertError(Orphan, zev_mustache:load(Dir, [~"orphan"])),
        ?assertError(Orphan, zev_mustache:load(Dir, [~"uses_orphan", ~"orphan"])),
        %% A partial outside the allowlist is missing even when its file exists.
        ?assertError({invalid_template, ~"page", {missing_partial, ~"rows/item"}},
            zev_mustache:load(Dir, [~"page"])),
        ?assertError({invalid_template, _, _}, zev_mustache:discover(Dir))
    end),
    %% A folder may be named like a template file; it is reported as unreadable.
    with_templates(#{"folder.mustache/inner" => ~"text"}, fun(Dir) ->
        ?assertError({template_file, ~"folder", eisdir}, zev_mustache:load(Dir, [~"folder"]))
    end).

with_templates(Files, Fun) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-mustache-" ++ integer_to_list(erlang:unique_integer([positive]))),
    try
        maps:foreach(fun(Name, Source) ->
            File = filename:join(Dir, Name ++ ".mustache"),
            ok = filelib:ensure_dir(File),
            ok = file:write_file(File, Source)
        end, Files),
        Fun(Dir)
    after file:del_dir_r(Dir)
    end.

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
        {1.25, <<"1.25|1.25|1.25">>}, {null, <<"||">>}, {nil, <<"||">>}, {undefined, <<"||">>},
        {fragment(), <<"<b>safe</b>|<b>safe</b>|<b>safe</b>">>}
    ]].

values(Value) ->
    render_source(<<"{{data.value}}|{{{data.value}}}|{{&data.value}}">>, #{value => Value}).

sections_keep_original_types_test() ->
    ?assertEqual(<<"&lt;Ada&gt; &amp;Bob empty">>, render_source(
        <<"{{#data.items}}{{name}} {{/data.items}}{{#data.absent}}wrong{{/data.absent}}"
          "{{^data.absent}}empty{{/data.absent}}">>,
        #{items => [#{name => <<"<Ada>">>}, #{name => <<"&Bob">>}], absent => false})).

%% `undefined` is absent like `null` and `nil`: what maps:get(Key, Map, undefined)
%% returns for a missing value hides a section and shows its inverted one.
absent_and_present_values_test_() ->
    Source = ~"{{#data.value}}shown{{/data.value}}{{^data.value}}hidden{{/data.value}}",
    Absent = [undefined, null, nil, false, [], "", <<>>],
    Present = [true, 0, 0.0, ~"text", 'Undefined', #{}, [undefined], {2027, 1, 1}],
    [?_assertEqual(~"hidden", render_source(Source, #{value => Value})) || Value <- Absent] ++
    [?_assertEqual(~"shown", render_source(Source, #{value => Value})) || Value <- Present] ++
    [?_assertEqual(~"hidden", render_source(Source, #{})),
        ?_assertEqual(~"hidden", render_source(Source, [{~"value", undefined}])),
        %% Fields of an absent value are missing, and an absent list item shows nothing.
        ?_assertEqual(~"none|[a][]", render_source(
            ~"{{^data.user.name}}none{{/data.user.name}}|{{#data.rows}}[{{.}}]{{/data.rows}}",
            #{user => undefined, rows => [~"a", undefined]}))].

date_as_text_test() ->
    Data = #{issued => {2027, 1, 1}},
    ?assertEqual(~"yes", render_source(~"{{#data.issued}}yes{{/data.issued}}", Data)),
    ?assertError({unsupported_template_value, [data, issued]},
        render_source(~"{{data.issued}}", Data)).

lambdas_rejected_test() ->
    ?assertError({template_lambdas_not_supported, [data, value]}, render_source(
        <<"{{#data.value}}example{{/data.value}}">>,
        #{value => fun(_, _) -> <<"<script>bad()</script>">> end})).

%% Request state is general storage. A page renders whatever state holds, as
%% long as its template does not read the value.
unread_values_render_test_() ->
    Clock = fun() -> error(called) end,
    Unread = #{
        function => #{clock => Clock},
        section_function => #{clock => fun(_, _) -> error(called) end},
        integer_keys => #{cart => #{1 => ~"widget"}},
        tuple_keys => #{users => #{{team, 7} => ~"Ada"}},
        string_keys => #{users => #{"ada" => ~"Ada"}},
        other_keys => #{seen => #{self() => 1, 1.5 => 2, [nested, list] => 3, #{} => 4}},
        improper_list => #{pair => [1 | 2]},
        nested => #{list => [#{deep => [Clock, #{2 => Clock}]}]}
    },
    [{atom_to_list(Label), [
        ?_assertEqual(~"static only", render_state(~"static only", State)),
        ?_assertEqual(~"Welcome, reader.",
            render_state(~"Welcome, {{state.visitor}}.", State#{visitor => ~"reader"}))
    ]} || Label := State <- Unread] ++ [
        ?_assertEqual(~"", render_state(~"{{state.clock.now}}", #{clock => Clock})),
        ?_assertError({template_lambdas_not_supported, [state, clock]},
            zev_mustache:render(~"test", #{state => #{clock => Clock},
                zev_live => #{example => fun(_) -> error(unused) end}},
                templates(~"{{state.clock}}"))),
        %% Naming `clock` under data does not read the one in state, and a tag
        %% inside a section that is not shown reads nothing.
        ?_assertEqual(~"noon|", zev_mustache:render(~"test",
            #{data => #{clock => ~"noon"}, state => #{clock => Clock}},
            templates(~"{{data.clock}}|{{#data.missing}}{{state.clock}}{{/data.missing}}"))),
        ?_assertEqual(~"reader", render_state(
            <<"{{data.clock}}{{data.cart}}{{data.users}}{{data.seen}}{{data.pair}}{{data.list}}"
                "{{data.deep}}{{state.visitor}}">>,
            lists:foldl(fun maps:merge/2, #{visitor => ~"reader"}, maps:values(Unread))))
    ].

%% Each way of reading a function fails with the path to it, and never calls it.
functions_fail_with_their_path_test_() ->
    Functions = [fun() -> error(called) end, fun(_) -> error(called) end,
        fun(_, _) -> error(called) end],
    Reads = [~"{{state.clock}}", ~"{{{state.clock}}}", ~"{{&state.clock}}",
        ~"{{#state.clock}}shown{{/state.clock}}", ~"{{^state.clock}}shown{{/state.clock}}",
        ~"{{#state}}{{^clock}}shown{{/clock}}{{/state}}"],
    [?_assertError({template_lambdas_not_supported, [state, clock]},
        render_state(Source, #{clock => Function})) || Function <- Functions, Source <- Reads].

function_paths_follow_lists_and_partials_test() ->
    Price = fun() -> error(called) end,
    Ctx = #{data => #{items => [#{name => ~"tea", price => 3}, #{<<"name">> => ~"jam", price => Price}]}},
    Row = ~"{{name}}{{^price}} free{{/price}};",
    Reader = fun(_, ~"row") -> {ok, Row} end,
    Options = #{templates => #{
        ~"names" => bbmustache:parse_binary(~"{{#data.items}}{{name}};{{/data.items}}"),
        ~"prices" => bbmustache:parse_binary(~"{{#data.items}}{{> row}}{{/data.items}}",
            [{partial_file_reader, Reader}])}},
    ?assertEqual(~"tea;jam;", zev_mustache:render(~"names", Ctx, Options)),
    ?assertError({template_lambdas_not_supported, [data, items, 2, price]},
        zev_mustache:render(~"prices", Ctx, Options)),
    ?assertError({template_lambdas_not_supported, [data, 3]},
        render_source(~"{{#data}}{{.}}{{/data}}", [~"a", ~"b", Price])).

improper_list_fails_with_its_path_test_() ->
    [?_assertError({unsupported_template_value, [state, pair]},
        render_state(Source, #{pair => [1 | 2]}))
        || Source <- [~"{{state.pair}}", ~"{{#state.pair}}x{{/state.pair}}",
            ~"{{^state.pair}}x{{/state.pair}}"]].

%% Text that is not UTF-8 fails where a variable shows it. The error gives the
%% path to the value and, with its stack trace, none of the bytes.
invalid_utf8_fails_with_its_path_test_() ->
    Latin1 = <<"Zo", 235, " private-bytes">>,
    CutOff = <<"private-bytes Zo", 195>>,
    Row = ~"{{name}};",
    Reader = fun(_, ~"row") -> {ok, Row} end,
    Partial = bbmustache:parse_binary(~"{{#data.rows}}{{> row}}{{/data.rows}}",
        [{partial_file_reader, Reader}]),
    Parsed = fun(Source) -> bbmustache:parse_binary(Source) end,
    Live = #{zev_live => #{~"date" => fun(_) -> ~"<i>live</i>" end}},
    Cases = [
        {Parsed(~"{{data.name}}"), #{data => #{name => Latin1}}, [data, name]},
        {Parsed(~"{{{data.name}}}"), #{data => #{name => Latin1}}, [data, name]},
        {Parsed(~"{{&data.name}}"), #{data => #{name => Latin1}}, [data, name]},
        {Parsed(~"{{data.name}}"), #{data => #{name => CutOff}}, [data, name]},
        {Parsed(~"{{data.name}}"), #{data => #{name => ["private-bytes ", <<235>>]}}, [data, name]},
        {Parsed(~"{{data.name}}"), #{data => #{name => "private-bytes" ++ [16#D800]}}, [data, name]},
        {Parsed(~"{{state.cart.7.label}}"), #{state => #{cart => #{7 => #{"label" => Latin1}}}},
            [state, cart, 7, "label"]},
        {Parsed(~"{{#data.tags}}{{.}} {{/data.tags}}"), #{data => #{tags => [~"fine", Latin1]}},
            [data, tags, 2]},
        {Partial, #{data => #{rows => [#{name => ~"Ada"}, #{~"name" => Latin1}]}},
            [data, rows, 2, ~"name"]},
        {Parsed(~"{{#data}}{{name}}{{/data}}"), #{data => [{~"name", Latin1}]}, [data, 1, ~"name"]},
        {Parsed(~"{{{live}}}{{params.id}}"), Live#{params => #{id => Latin1}}, [params, id]},
        {Parsed(~"{{assets.urls.logo}}"), #{assets => #{urls => #{~"logo" => Latin1}}},
            [assets, urls, ~"logo"]}
    ],
    [fun() ->
        try zev_mustache:render(~"test", Ctx, Options) of
            Body -> error({rendered, Body})
        catch error:Reason:Stack ->
            ?assertEqual({template_value_not_utf8, Path}, Reason),
            ?assertEqual(nomatch, binary:match(term_to_binary(Stack), ~"private-bytes"))
        end
    end || {Template, Ctx, Path} <- Cases,
        Loaded <- [#{templates => #{~"test" => Template}}],
        %% The bundle prepares the asset snapshot once, ahead of any request.
        Options <- [Loaded, zev_mustache:with_assets(Loaded, maps:get(assets, Ctx, #{}))]].

%% Only showing the value fails: testing it in a section, or never reaching
%% it, renders as before and does no work to find a path.
unshown_invalid_utf8_renders_test() ->
    Latin1 = <<"Zo", 235>>,
    State = #{name => Latin1, names => [Latin1], other => ~"shown"},
    Source = <<"{{#state.name}}named{{/state.name}}{{^state.name}}unnamed{{/state.name}}|"
        "{{#state.names}}item{{/state.names}}|{{#state.missing}}{{state.name}}{{/state.missing}}|"
        "{{state.other}}">>,
    Session = trace:session_create(?MODULE, self(), []),
    try
        Where = {zev_mustache, where, 3},
        1 = trace:function(Session, Where, true, [call_count]),
        ?assertEqual(~"named|item||shown", render_state(Source, State)),
        ?assertEqual({call_count, 0}, trace:info(Session, Where, call_count)),
        ?assertError({template_value_not_utf8, [state, name]},
            render_state(~"{{state.other}} {{state.name}}", State)),
        ?assertEqual({call_count, 1}, trace:info(Session, Where, call_count))
    after
        trace:session_destroy(Session)
    end.

%% A tag names an integer key by its decimal text, and a string key by its text.
integer_and_string_keys_test() ->
    State = #{cart => #{1 => ~"widget", -2 => ~"refund", 30 => #{name => ~"<kettle>"}},
        users => #{"ada" => ~"Ada", {team, 7} => ~"unnamed"}},
    ?assertEqual(~"widget|refund|&lt;kettle&gt;|Ada", render_state(
        ~"{{state.cart.1}}|{{state.cart.-2}}|{{state.cart.30.name}}|{{state.users.ada}}", State)),
    ?assertEqual(~"widget and &lt;kettle&gt;", render_state(
        ~"{{#state.cart}}{{1}} and {{#30}}{{name}}{{/30}}{{/state.cart}}", State)),
    %% Only the decimal form names the key; a missing name is empty, as for any map.
    ?assertEqual(~"||none", render_state(
        ~"{{state.cart.01}}|{{state.cart.+1}}|{{^state.cart.2}}none{{/state.cart.2}}", State)).

%% When keys of different types share a name, the binary wins, then the
%% string, the atom, and the integer, in small and large maps alike.
shared_names_test_() ->
    Padding = #{Number => Number || Number <- lists:seq(100, 400)},
    Shared = [
        {#{1 => ~"integer", ~"1" => ~"binary"}, ~"{{state.1}}", ~"binary"},
        {#{name => ~"atom", ~"name" => ~"binary"}, ~"{{state.name}}", ~"binary"},
        {#{name => ~"atom", "name" => ~"string"}, ~"{{state.name}}", ~"string"},
        {#{1 => ~"integer", '1' => ~"atom"}, ~"{{state.1}}", ~"atom"},
        {#{1 => ~"integer", '1' => ~"atom", "1" => ~"string", ~"1" => ~"binary", other => ~"kept"},
            ~"{{state.1}} {{state.other}}", ~"binary kept"}
    ],
    [?_assertEqual(Expected, render_state(Source, maps:merge(Extra, State)))
        || {State, Source, Expected} <- Shared, Extra <- [#{}, Padding]].

%% The prepared bindings depend on what the template names, not on how much
%% else the request carries.
unread_state_adds_no_work_test() ->
    Cart = #{Id => #{name => ~"widget", tags => [~"a", ~"b"]} || Id <- lists:seq(1, 50000)},
    Calls = fun(Source, State) ->
        Session = trace:session_create(?MODULE, self(), []),
        try
            Normalize = {zev_mustache, normalize, 3},
            1 = trace:function(Session, Normalize, true, [call_count]),
            Body = render_state(Source, State),
            {call_count, Count} = trace:info(Session, Normalize, call_count),
            {Body, Count}
        after
            trace:session_destroy(Session)
        end
    end,
    Small = #{visitor => ~"reader"},
    Large = maps:merge(Cart, Small#{cart => Cart, clock => fun() -> error(called) end}),
    ?assertEqual(Calls(~"static only", Small), Calls(~"static only", Large)),
    ?assertEqual(Calls(~"Welcome, {{state.visitor}}.", Small),
        Calls(~"Welcome, {{state.visitor}}.", Large)),
    ?assertMatch({~"widget", Count} when Count < 20, Calls(~"{{state.cart.7.name}}", Large)).

%% Supported data renders byte for byte as it did before unread values were skipped,
%% except that `undefined` now inserts nothing, as `null` and `nil` do.
supported_data_is_unchanged_test() ->
    Page = <<"<h1>{{data.title}}</h1>\n"
        "{{#data.items}}\n  {{> row}}\n{{/data.items}}\n"
        "{{^data.items}}\n<p>none</p>\n{{/data.items}}\n"
        "{{^data.missing}}\n<p>missing</p>\n{{/data.missing}}\n"
        "{{#data.flags.on}}on{{/data.flags.on}}{{^data.flags.off}}off{{/data.flags.off}}\n"
        "{{data.count}} {{data.ratio}} {{data.null}}{{data.nil}}|{{data.undefined}}|{{data.string}}|"
        "{{state.site.name}}|{{params.id}}\n"
        "{{#data.pairs}}{{label}}{{/data.pairs}} {{#data.tags}}[{{.}}]{{/data.tags}}\n"
        "{{#data.items}}{{^asset}}no asset{{/asset}}{{/data.items}}">>,
    Row = <<"<li>{{name}} {{^role}}(guest){{/role}}{{#role}}({{role}}){{/role}}\n"
        "{{^active}}\n  inactive\n{{/active}}\n</li>\n">>,
    Reader = fun(_, ~"row") -> {ok, Row} end,
    Options = #{templates => #{~"page" =>
        bbmustache:parse_binary(Page, [{partial_file_reader, Reader}])}},
    Ctx = #{data => #{title => ~"Team <1>",
            items => [#{name => ~"Ada", role => ~"lead", active => true},
                #{~"name" => ~"Bob & co", active => false}],
            flags => #{on => true, off => false}, count => 42, ratio => 1.5,
            null => null, nil => nil, undefined => undefined, string => "chars",
            pairs => [{~"label", ~"paired"}], tags => [~"a", ~"b"]},
        state => #{site => #{~"name" => ~"Fieldnotes"}}, params => #{id => 7}},
    ?assertEqual(<<"<h1>Team &lt;1&gt;</h1>\n  <li>Ada (lead)\n  </li>\n"
        "  <li>Bob &amp; co (guest)\n    inactive\n</li>\n<p>missing</p>\nonoff\n"
        "42 1.5 ||chars|Fieldnotes|7\npaired [a][b]\n">>,
        zev_mustache:render(~"page", Ctx, Options)).

render_state(Source, State) ->
    zev_mustache:render(~"test", #{state => State}, templates(Source)).

templates(Source) -> #{templates => #{~"test" => bbmustache:parse_binary(Source)}}.

render_source(Source, Data) ->
    zev_mustache:render(<<"test">>, #{data => Data},
        #{templates => #{<<"test">> => bbmustache:parse_binary(Source)}}).
