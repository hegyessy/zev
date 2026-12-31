%% Exercises the public page, layout, renderer, and rendered-content boundaries.
-module(html_interop_tests).
-include_lib("eunit/include/eunit.hrl").
-include_lib("zev_html/include/zev_html.hrl").
-export([get/1, render/1, render/3]).

get(#{state := State}) ->
    {render, #{title => ~"<Title>", label => ~"<Name> & 東京"},
        maps:get(response, State, #{})}.

render(#{content := Content, state := State} = Ctx) ->
    case maps:get(layout_engine, State, html) of
        mustache -> zev_view:template(Ctx, ~"layout");
        html -> zev_html:render(?Document(?Html([
            ?Head(?Title(maps:get(title, maps:get(data, Ctx)))),
            ?Body(zev_html:raw(zev_view:content(Content)))
        ])))
    end;
render(#{data := Data, state := State} = Ctx) ->
    Result = case maps:get(page_engine, State, html) of
        mustache -> zev_view:template(Ctx, ~"page");
        html ->
            Badge = zev_view:fragment(Ctx, ~"badge", #{label => maps:get(label, Data)}, #{}),
            zev_html:render(?Main([
                ?H1(maps:get(label, Data)),
                zev_html:raw(zev_view:content(Badge))
            ]))
    end,
    case maps:get(no_layout, State, false) of
        true -> zev_view:view(Result, #{layout => false});
        false -> Result
    end.

render(~"adapter", #{data := #{label := Label}}, _) ->
    zev_html:render(?P(Label)).

response(State) ->
    Templates = #{templates => maps:map(fun(_, Source) -> bbmustache:parse_binary(Source) end, #{
        ~"layout" => ~"<!doctype html><html><head><title>{{data.title}}</title></head><body>{{{content}}}</body></html>",
        ~"page" => ~"<main><h1>{{data.label}}</h1></main>",
        ~"badge" => ~"<span>{{data.label}}</span>"
    })},
    View = #{engine => mustache, layout => ?MODULE,
        engines => #{mustache => {zev_mustache, Templates}, html => {?MODULE, #{}}}},
    Middleware = fun(Ctx, Next) -> Next(Ctx#{state => State}) end,
    Handler = case maps:get(adapter, State, false) of
        true -> zev_view:page(~"adapter", #{engine => html, layout => false,
            data => #{label => ~"<adapter>"}});
        false -> zev_view:page(?MODULE)
    end,
    App = zev_web:compile([{get, ~"/", Handler}], [Middleware, zev_view:middleware(View)]),
    zev_web:handle(App, zev_web:request(get, ~"/")).

mixed_engines_test_() ->
    [?_test(begin
        #{status := 200, headers := #{~"content-type" := ~"text/html; charset=utf-8"}, body := Body} =
            response(#{page_engine => Page, layout_engine => Layout}),
        Html = iolist_to_binary(Body),
        ?assertNotEqual(nomatch, binary:match(Html, ~"<h1>&lt;Name&gt; &amp; 東京</h1>")),
        ?assertEqual(1, length(binary:matches(Html, ~"<!doctype html>"))),
        ?assertEqual(nomatch, binary:match(Html, ~"&amp;lt;")),
        ?assertNotEqual(nomatch, binary:match(Html, ~"<title>&lt;Title&gt;</title>"))
    end) || {Page, Layout} <- [{html, html}, {html, mustache}, {mustache, html}]].

response_metadata_and_layout_override_test() ->
    #{status := 422, headers := #{~"x-html" := ~"checked"}, body := Body} = response(#{
        no_layout => true, response => #{status => 422, headers => #{~"x-html" => ~"checked"}}}),
    ?assertEqual(~"<main><h1>&lt;Name&gt; &amp; 東京</h1><span>&lt;Name&gt; &amp; 東京</span></main>",
        iolist_to_binary(Body)).

application_renderer_test() ->
    #{status := 200, body := Body} = response(#{adapter => true}),
    ?assertEqual(~"<p>&lt;adapter&gt;</p>", iolist_to_binary(Body)).

tagged_content_needs_explicit_raw_conversion_test() ->
    Content = {zev_html, [~"<strong>", [~"Trusted"], ~"</strong>"]},
    ?assertException(error, {invalid_html, _, _}, zev_html:render(Content)),
    ?assertEqual(~"<div><strong>Trusted</strong></div>", iolist_to_binary(zev_html:render(
        ?Div(zev_html:raw(zev_view:content(Content)))))).
