-module(zev_response_tests).
-include_lib("eunit/include/eunit.hrl").
-export([routes/0, metadata/2, render/3]).

routes() ->
    zev_web:group([zev:browser()], [
        zev:get(~"/teams/:team", ~"form"),
        zev:post(~"/teams/:team", fun submit/1)
    ]).

submit(#{state := #{form := #{~"name" := ~"Ada"}}}) ->
    zev_http:redirect(~"/done");
submit(#{state := #{form := Fields}} = Ctx) ->
    zev:render(Ctx, 422, ~"form", Fields).

browser_post_test() ->
    Path = ~"/teams/blue",
    ?assertEqual({post, Path, fun submit/1}, zev:post(Path, fun submit/1)),
    Options = #{static => false, views => views(),
        sessions => #{origin => ~"https://app.test"}},
    zev_test:with_app(?MODULE, Options, fun(Client) ->
        {Page, C1} = zev_test:get(Client, Path),
        Form = zev_test:form(Page, Path),
        {Denied, C2} = zev_test:submit(C1, Form, #{~"csrf" => ~"wrong", ~"name" => ~"Ada"}),
        ?assertMatch(#{status := 403}, Denied),
        {Invalid, C3} = zev_test:submit(C2, Form, #{~"name" => ~"<Zoë> &"}),
        ?assertMatch(#{status := 422, headers := #{~"content-type" := ~"text/html; charset=utf-8"}}, Invalid),
        Body = zev_test:body(Invalid),
        ?assertMatch({_, _}, binary:match(Body, ~"blue &lt;Zoë&gt; &amp;")),
        ?assertEqual(1, length(binary:matches(Body, ~"<main>"))),
        {Saved, _} = zev_test:submit(C3, zev_test:form(Invalid, Path), #{~"name" => ~"Ada"}),
        ?assertMatch(#{status := 303, headers := #{~"location" := ~"/done"}}, Saved),
        {WrongMethod, _} = zev_test:request(Client, put, Path, #{}),
        ?assertMatch(#{status := 405}, WrongMethod)
    end).

views() ->
    Templates = #{~"form" => bbmustache:parse_binary(~"""
        <form action="/teams/{{params.team}}" method="post">
          <input type="hidden" name="csrf" value="{{state.csrf}}">
          {{params.team}} {{data.name}}
        </form>
        """),
        ~"body" => bbmustache:parse_binary(~"{{data.message}}"),
        ~"layout" => bbmustache:parse_binary(~"{{{head}}}<main>{{data.title}}{{{content}}}</main>")},
    #{engine => mustache, layout => ~"layout",
        engines => #{mustache => {zev_mustache, #{templates => Templates}}}}.

template_response_test() ->
    Ctx = #{view => views(), data => #{title => ~"Old", message => ~" page"}},
    ?assertEqual(~"<main>Old page</main>", zev_test:body(zev:render(Ctx, ~"body"))),
    Data = #{message => ~"Replacement"},
    View = Ctx#{data => Data},
    Expected = zev_view:response(View, zev_view:template(View, ~"body")),
    ?assertEqual(Expected, zev:render(Ctx, ~"body", Data)),
    ?assertEqual(Expected#{status := 422}, zev:render(Ctx, 422, ~"body", Data)),
    Bare = Ctx#{view := (views())#{layout := false}},
    ?assertEqual(~"Replacement", zev_test:body(zev:render(Bare, ~"body", Data))),
    ?assertError({unknown_template, ~"absent"}, zev:render(Ctx, ~"absent")),
    ?assertError({invalid_option, view, status, {expected_integer_range, 200, 599}},
        zev:render(Ctx, 600, ~"body", #{})).

metadata(~"body", _) -> #{title => ~"Default", styles => [~"/app.css"]};
metadata(_, _) -> #{}.

render(Name, Ctx, Options) -> zev_mustache:render(Name, Ctx, Options).

configured_renderer_test() ->
    #{engines := #{mustache := {_, Options}}} = View = views(),
    Config = View#{engine := custom, engines := #{custom => {?MODULE, Options}}},
    Body = zev_test:body(zev:render(#{view => Config}, 422, ~"body", #{title => ~"Custom"})),
    ?assertEqual(1, length(binary:matches(Body, ~"/app.css"))),
    ?assertMatch({_, _}, binary:match(Body, ~"<main>Custom</main>")).

html_response_test() ->
    Tree = [[], [zev_html:element(p, #{title => ~"A & B"}, ~"<Zoë>")]],
    Html = ~B|<p title="A &amp; B">&lt;Zoë&gt;</p>|,
    Ctx = #{view => views(), data => #{title => ~"Title"}},
    Page = zev:html(Ctx, Tree),
    ?assertEqual(zev_http:html(maps:get(body, Page)), Page),
    ?assertEqual(<<"<main>Title", Html/binary, "</main>">>, zev_test:body(Page)),
    ?assertEqual(Page#{status := 422}, zev:html(Ctx, 422, Tree)),
    ?assertEqual(Html, zev_test:body(zev:html(#{}, Tree))),
    ?assertError({invalid_option, view, status, {expected_integer_range, 200, 599}},
        zev:html(Ctx, 199, Tree)),
    ?assertError({invalid_html, invalid_child, _}, zev:html(Ctx, false)),
    ?assertEqual(<<>>, iolist_to_binary(zev_view:content(zev:fragment([])))),
    ?assertEqual(~"&lt;b&gt;", iolist_to_binary(zev_view:content(zev:fragment(~"<b>")))),
    Mixed = zev:render(Ctx, ~"body", #{message => zev:fragment(Tree)}),
    ?assertEqual(<<"<main>", Html/binary, "</main>">>, zev_test:body(Mixed)).

document_requires_layout_free_response_test() ->
    Doc = zev_html:document(zev_html:element(html, zev_html:element(body, ~"Hello"))),
    ?assertEqual(~"<!doctype html><html><body>Hello</body></html>",
        zev_test:body(zev:html(#{}, Doc))),
    ?assertError({invalid_html, nested_document, _}, zev:fragment(Doc)),
    ?assertError({invalid_html, nested_document, _}, zev:html(#{view => views()}, Doc)).

escape_contexts_test() ->
    lists:foreach(fun({Input, Text, Attr, Quoted}) ->
        Tree = zev_html:element(p, #{title => Input}, Input),
        ?assertEqual(<<"<p title=\"", Attr/binary, "\">", Text/binary, "</p>">>,
            iolist_to_binary(zev_html:render(Tree))),
        ?assertEqual(Quoted, zev_view:escape(Input)),
        ?assertEqual(<<"<a href='", Quoted/binary, "'>link</a>">>,
            zev_static_html:map_links(~"<a href='x'>link</a>", fun(~"x") -> Input end))
    end, [
        {~"&<>", ~"&amp;&lt;&gt;", ~"&amp;&lt;&gt;", ~"&amp;&lt;&gt;"},
        {~"\"'", ~"\"'", ~"&quot;'", ~"&quot;&#39;"},
        {<<0>>, ~"�", ~"�", <<0>>},
        {~"café", ~"café", ~"café", ~"café"}
    ]).
