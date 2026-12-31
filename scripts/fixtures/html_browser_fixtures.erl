%% Compiled in the fresh consumer: browsers see real serializer output.
-module(html_browser_fixtures).
-include_lib("zev_html/include/zev_html.hrl").
-export([write/1]).

write(Path) ->
    Members = [{~"Alice", ~"Builder"}, {~"Bob", ~"Writer"}],
    Fixtures = #{
        document => ?Document(?Html(#{lang => ~"en"}, [
            ?Head(?Title(~"Zoë & 東京")),
            ?Body(?Main([
                ?H1(~"5 < 7 & 9 > 3"),
                ?P(#{~"data-quote" => ~"\"<&"}, ~"&amp;")
            ]))
        ])),
        table => ?Table([
            ?Caption(~"Team"),
            ?Thead(?Tr(?Th(~"Name"))),
            ?Tbody(?Tr(?Td(~"Zoë & 東京")))
        ]),
        row => ?Tr([?Td(~"A"), ?Td(~"B")]),
        states => ?Div([?Button(zev_html:attrs([
            {type, ~"button"},
            {class, zev_html:classes([~"button", {~"is-expanded", Expanded}])},
            {disabled, Expanded},
            {~"aria-expanded", Expanded},
            {~"aria-controls", ~"details"},
            {~"aria-describedby", ~"help", Expanded}
        ]), ~"Details") || Expanded <- [false, true]]),
        form => ?Form(#{method => ~"get", action => ~"/notes"}, [
            ?Label(#{'for' => ~"name"}, ~"Name"),
            ?Input(#{id => ~"name", name => ~"name", value => ~"\"<&", required => true}),
            ?Input(#{type => ~"checkbox", checked => false, disabled => true}),
            ?Select(?Option(#{selected => true}, ~"Member")),
            ?Button(#{type => ~"submit"}, ~"Save")
        ]),
        raw_text => ?Document(?Html([
            ?Head([
                ?Script(~"globalThis.htmlFixture = 1 < 2 && 3 > 2;"),
                ?Style(~"main > p { color: red; }"),
                ?Title(~"A < B & C")
            ]),
            ?Body(zev_html:element(iframe, ~"A < B & C"))
        ])),
        newlines => ?Div([
            zev_html:element(pre, [~"\r", ~"\nLine\rTwo"]),
            ?Textarea(~"\nA < B & C"),
            zev_html:element(listing, ~"\nCode")
        ]),
        composition => ?Dl([
            [[?Dt(Name), ?Dd(Bio)] || {Name, Bio} <:- Members],
            [?Dt(~"Guest"), ?Dd(~"Visitor")]
        ])
    },
    Html = maps:map(fun(_, Tree) -> iolist_to_binary(zev_html:render(Tree)) end, Fixtures),
    file:write_file(Path, json:encode(Html)).
