%% Shared shell only. Each experiment owns its own state and routes.
-module(commons).
-moduledoc false.
-behaviour(zev_app).
-include_lib("zev_html/include/zev_html.hrl").
-export([config/0, children/0, routes/0, page/4, data_dir/0, demo/0]).

config() ->
    Port = list_to_integer(os:getenv("PORT", "4475")),
    Origin = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    {ok, Board} = file:read_file("experiments/commons/board.js"),
    {ok, Pulse} = file:read_file("experiments/commons/pulse.js"),
    #{ip => {127,0,0,1}, port => Port, request_log => false, views => false,
      static => #{include => [fun zev_live:assets/0, fun() -> #{~"board.js" => Board, ~"pulse.js" => Pulse} end]},
      sessions => #{store => memory, origin => Origin, development_http => true}}.

children() -> world:children() ++ board:children() ++ pulse:children().
routes() ->
    [{get, ~"/", [zev:browser()], fun(_) -> zev_http:redirect(~"/world") end}]
        ++ world:routes() ++ board:routes() ++ pulse:routes().

data_dir() -> application:get_env(commons, data_dir, "experiments/commons/data").
demo() -> application:get_env(commons, demo, true).

page(Ctx, Name, Title, Body) ->
    {ok, Base} = file:read_file("experiments/commons/commons.css"),
    {ok, Style} = file:read_file("experiments/commons/" ++ atom_to_list(Name) ++ ".css"),
    Links = [{world, ~"World"}, {board, ~"Board"}, {pulse, ~"Pulse"}],
    Tree = ?Html(#{lang => ~"en"}, [
        ?Head([
            ?Meta(#{charset => ~"utf-8"}),
            ?Meta(#{name => ~"viewport", content => ~"width=device-width, initial-scale=1"}),
            ?Title([Title, ~" · Commons"]),
            ?Style([Base, Style]),
            case Name of
                board -> ?Script(#{src => zev_assets:url(Ctx, ~"board.js"), defer => true}, []);
                pulse -> ?Script(#{src => zev_assets:url(Ctx, ~"pulse.js"), defer => true}, []);
                _ -> []
            end,
            ?Script(#{src => zev_assets:url(Ctx, ~"zev-live.js"), defer => true}, [])
        ]),
        ?Body(#{class => atom_to_binary(Name)}, [
            ?Header(#{class => ~"mast"}, ?Div([
                ?A(#{class => ~"brand", href => ~"/"}, [?Span(#{'aria-hidden' => ~"true"}, ~"✳"), ~" Commons"]),
                ?Nav(#{'aria-label' => ~"Experiments"}, [
                    ?A(#{href => <<"/", (atom_to_binary(Key))/binary>>,
                         'aria-current' => case Key of Name -> ~"page"; _ -> ~"false" end}, Text)
                    || {Key, Text} <- Links])
            ])),
            ?Main([?H1(Title), Body]),
            ?Footer(#{class => ~"byline"}, ~"Ze’ev   /   Local multiplayer experiments")
        ])
    ]),
    zev_http:header(~"cache-control", ~"no-store", zev_http:html(200, zev_html:render(?Document(Tree)))).
