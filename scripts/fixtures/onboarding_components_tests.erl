%% Render the exact documentation snippets installed into a generated app.
-module(fieldnotes_components_tests).
-include_lib("eunit/include/eunit.hrl").

shared_page_and_layout_test() ->
    App = zev:compile(fieldnotes, #{port => 0, sessions => false}),
    Team = body(zev_web:handle(App, zev_web:request(get, <<"/teams/gardeners">>))),
    contains(Team, <<"<h1>Neighborhood gardeners</h1>">>),
    contains(Team, <<"<h2>Ada</h2>">>),
    contains(Team, <<"<h2>Sam</h2>">>),
    contains(Team, <<"Happy to help">>),
    contains(Team, <<"Busy growing">>),
    ?assertEqual(2, length(binary:matches(Team, <<"Part of Fieldnotes">>))),
    contains(Team, <<"<title>Meet the gardeners</title>">>),
    Home = body(zev_web:handle(App, zev_web:request(get, <<"/">>))),
    lists:foreach(fun(Html) ->
        contains(Html, <<"aria-label=\"Main navigation\"">>),
        contains(Html, <<"Good things grow together.">>),
        ?assertEqual(1, length(binary:matches(Html, <<"<!doctype html>">>))),
        ?assertEqual(1, length(binary:matches(Html, <<"<main>">>)))
    end, [Team, Home]).

empty_and_optional_sections_test() ->
    Ctx = context(),
    #{data := Data = #{team := Team}} = Ctx,
    Empty = render(<<"team">>, Ctx#{data => Data#{team => Team#{members => []}}}),
    contains(Empty, <<"No members yet. Check back soon.">>),
    absent(Empty, <<"class=\"member-card\"">>),
    NoSite = render(<<"team">>, Ctx#{state => #{}}),
    contains(NoSite, <<"<h2>Ada</h2>">>),
    absent(NoSite, <<"Part of">>).

nested_values_are_escaped_test() ->
    Ctx = context(),
    #{data := Data = #{team := Team}} = Ctx,
    Member = #{name => <<"<Ada>">>, role => <<"<script>unsafe</script>">>, available => true},
    Html = render(<<"team">>, Ctx#{
        data => Data#{team => Team#{members => [Member]}},
        state => #{site => #{name => <<"<Fieldnotes>">>}}}),
    contains(Html, <<"<h2>&lt;Ada&gt;</h2>">>),
    contains(Html, <<"&lt;script&gt;unsafe&lt;/script&gt;">>),
    contains(Html, <<"Part of &lt;Fieldnotes&gt;">>),
    absent(Html, <<"<script>">>),
    absent(Html, <<"Busy growing">>).

reuse_with_another_data_shape_test() ->
    Ctx = context(),
    Person = #{name => <<"Jo">>, role => <<"Compost care">>, available => false},
    Html = render(<<"featured">>, Ctx#{data => #{featured => Person}}),
    contains(Html, <<"<h2>Jo</h2>">>),
    contains(Html, <<"Compost care">>),
    contains(Html, <<"Busy growing">>),
    contains(Html, <<"Part of Fieldnotes">>),
    absent(Html, <<"Happy to help">>).

missing_field_falls_back_to_parent_test() ->
    Ctx = context(),
    #{data := Data = #{team := Team}} = Ctx,
    Member = #{role => <<"Seed keeper">>, available => false},
    Html = render(<<"team">>, Ctx#{data => Data#{team => Team#{members => [Member]}}}),
    %% This surprising behavior is called out explicitly in the guide.
    contains(Html, <<"<h2>Neighborhood gardeners</h2>">>).

layout_choices_test() ->
    Ctx = context(),
    FocusedHandler = zev_view:page(fieldnotes_focused_page),
    Focused = body(FocusedHandler(Ctx)),
    contains(Focused, <<"<main class=\"focused-page\">">>),
    contains(Focused, <<"<title>Meet the gardeners</title>">>),
    contains(Focused, <<"href=\"/static/site.css\"">>),
    contains(Focused, <<"<h2>Ada</h2>">>),
    ?assertEqual(1, length(binary:matches(Focused, <<"<!doctype html>">>))),
    absent(Focused, <<"<footer>">>),
    BareHandler = zev_view:page(fieldnotes_bare_page),
    Bare = body(BareHandler(Ctx)),
    contains(Bare, <<"<h1>Neighborhood gardeners</h1>">>),
    contains(Bare, <<"Part of Fieldnotes">>),
    absent(Bare, <<"<!doctype html>">>),
    absent(Bare, <<"<header>">>),
    absent(Bare, <<"<footer>">>).

context() ->
    Base = #{state => #{}, params => #{<<"slug">> => <<"gardeners">>},
             request => #{method => <<"GET">>}},
    {render, Data} = fieldnotes_team_page:get(Base),
    %% Use the actual middleware example to prepare request state.
    Ctx = fieldnotes_site:context(Base, fun(NextCtx) -> NextCtx end),
    Templates = zev_mustache:discover(filename:join(code:priv_dir(fieldnotes), "views")),
    Ctx#{data => Data, assets => #{prefix => <<"/static">>},
         view => #{engine => mustache, engines => #{mustache => {zev_mustache, Templates}},
                   layout => ~"layouts/site"}}.

render(Name, #{view := #{engines := #{mustache := {_, Templates}}}} = Ctx) ->
    iolist_to_binary(zev_mustache:render(Name, Ctx, Templates)).

body(#{status := 200, body := Body}) -> iolist_to_binary(Body).
contains(Html, Text) -> ?assertNotEqual(nomatch, binary:match(Html, Text)).
absent(Html, Text) -> ?assertEqual(nomatch, binary:match(Html, Text)).
