%% A members page with 100 rows.
-module(bench_page).
-moduledoc false.
-include("zev_html.hrl").
-export([rows/0, tree/1]).

rows() ->
    [member(integer_to_binary(I), I rem 3, I rem 2 =:= 0) || I <- lists:seq(1, 100)].

member(Id, Group, Active) ->
    Role = case Group of
        0 -> ~"Seed keeper";
        1 -> ~"Plant care & watering";
        2 -> ~"Compost <lead>"
    end,
    #{id => Id, name => <<"Member ", Id/binary>>, role => Role, active => Active,
      email => <<"member", Id/binary, "@example.com">>}.

tree(Rows) ->
    ?Document(?Html(#{lang => ~"en"}, [
        ?Head([
            ?Meta(#{charset => ~"utf-8"}),
            ?Meta(#{name => ~"viewport", content => ~"width=device-width, initial-scale=1"}),
            ?Title(~"Team members"),
            ?Link(#{rel => ~"stylesheet", href => ~"/static/site.css"})
        ]),
        ?Body(#{class => ~"bg-white text-gray-900"}, [
            ?Header(?Nav(#{class => ~"flex gap-4 p-4"}, [
                ?A(#{href => ~"/"}, ~"Home"),
                ?A(#{href => ~"/members"}, ~"Members"),
                ?A(#{href => ~"/notes"}, ~"Notes"),
                ?A(#{href => ~"/about"}, ~"About")
            ])),
            page(Rows),
            ?Footer(#{class => ~"p-4 text-sm"}, ~"Written with Erlang")
        ])
    ])).

page(Rows) ->
    ?Main(#{class => ~"mx-auto max-w-4xl p-6"}, [
        ?H1(#{class => ~"text-2xl font-bold"}, ~"Team members"),
        ?P(#{class => ~"text-sm text-gray-600"}, ~"Everyone who looks after the garden."),
        ?Table(#{class => ~"min-w-full divide-y divide-gray-200"}, [
            ?Thead(?Tr([
                ?Th(#{scope => ~"col", class => ~"px-3 py-2 text-left"}, ~"Name"),
                ?Th(#{scope => ~"col", class => ~"px-3 py-2 text-left"}, ~"Email"),
                ?Th(#{scope => ~"col", class => ~"px-3 py-2 text-left"}, ~"Role"),
                ?Th(#{scope => ~"col", class => ~"px-3 py-2 text-left"}, ~"Status"),
                ?Th(#{scope => ~"col", class => ~"px-3 py-2"}, ~"")
            ])),
            ?Tbody([row(Row) || Row <- Rows])
        ])
    ]).

row(#{id := Id, name := Name, email := Email, role := Role, active := Active}) ->
    Badge = zev_html:classes([~"badge", {~"badge-active", Active}, {~"badge-idle", not Active}]),
    ?Tr(#{class => ~"hover:bg-gray-50"}, [
        ?Td(#{class => ~"px-3 py-2 font-medium"}, Name),
        ?Td(#{class => ~"px-3 py-2"}, ?A(#{href => <<"mailto:", Email/binary>>}, Email)),
        ?Td(#{class => ~"px-3 py-2"}, Role),
        ?Td(#{class => ~"px-3 py-2"}, ?Span(#{class => Badge},
            case Active of true -> ~"Active"; false -> ~"Idle" end)),
        ?Td(#{class => ~"px-3 py-2 text-right"},
            ?A(#{href => <<"/members/", Id/binary>>, class => ~"link"}, ~"Edit"))
    ]).
