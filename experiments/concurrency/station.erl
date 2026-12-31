-module(station).
-moduledoc false.
-behaviour(zev_app).
-include_lib("zev_html/include/zev_html.hrl").
-export([config/0, routes/0, children/0, page/4]).

config() ->
    Port = list_to_integer(os:getenv("PORT", "4472")),
    Origin = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    {ok, Client} = file:read_file("experiments/concurrency/editor.js"),
    #{ip => {127,0,0,1}, port => Port, request_log => false, views => false,
      static => #{include => [fun zev_live:assets/0, fun() -> #{~"editor.js" => Client} end]},
      sessions => #{store => memory, origin => Origin, development_http => true}}.

children() ->
    [#{id => Name, start => {station_room, start_link, [Name]}}
        || Name <- [station_notes, station_log, station_poll]].

routes() ->
    Browser = [zev:browser()],
    zev_live:components(station_editor, lists:append([
        [{get, Path, Browser, fun station_editor:edit/1},
         {post, Path, Browser, fun station_editor:update/1}] || Path <- [~"/", ~"/log"]])) ++
    zev_live:components(station_poll, [{get, ~"/poll", Browser, fun station_poll:page/1}]).

page(#{request := #{path := Path}} = Ctx, Status, Title, Body) ->
    Links = [{~"/", ~"Notes"}, {~"/log", ~"Log"}, {~"/poll", ~"Poll"}],
    Tree = ?Html(#{lang => ~"en"}, [
        ?Head([
            ?Meta(#{charset => ~"utf-8"}),
            ?Meta(#{name => ~"viewport", content => ~"width=device-width, initial-scale=1"}),
            ?Title(Title), ?Style(css()),
            case Path of
                ~"/poll" -> [];
                _ -> ?Script(#{src => zev_assets:url(Ctx, ~"editor.js"), defer => true}, [])
            end,
            ?Script(#{src => zev_assets:url(Ctx, ~"zev-live.js"), defer => true}, [])
        ]),
        ?Body([
            ?Nav([?Strong(~"Field station") | [
                case P of Path -> ?Span(#{'aria-current' => ~"page"}, Label);
                    _ -> ?A(#{href => P}, Label) end || {P, Label} <- Links]]),
            ?Main([?H1(Title), Body]),
            ?P(#{class => ~"hint"}, ~"Local demo · Restarting clears all notes and votes.")
        ])
    ]),
    zev_http:header(~"cache-control", ~"no-store", zev_http:html(Status, zev_html:render(?Document(Tree)))).

css() ->
    ~"""
    * { box-sizing: border-box }
    body { margin: auto; max-width: 70rem; padding: 0 5%; background: #f7f7f0;
      color: #173c32; font: 1rem/1.55 system-ui; overflow-wrap: anywhere }
    nav, .option { display: flex; align-items: center; flex-wrap: wrap; gap: 1rem }
    nav { padding: 1.4rem 0; border-bottom: 1px solid #b6c6bc }
    nav strong { margin-right: auto; font: bold 1.3rem Georgia }
    a, summary { color: #146351; text-underline-offset: .22em; cursor: pointer }
    [aria-current] { font-weight: bold }
    h1, h2 { font: normal clamp(2.3rem,5vw,3.6rem)/1.12 Georgia; letter-spacing: -.035em }
    h2 { font-size: 2rem }
    .spread { display: grid; grid-template-columns: repeat(auto-fit,minmax(min(22rem,100%),1fr)); gap: 2rem }
    .spread > *, form, section, [data-zev-live] { min-width: 0 }
    section { background: white; padding: 1.5rem; border-top: 4px solid #278272 }
    section strong, label { font-weight: 650; color: #146351 }
    .pad { position: relative; margin-top: .75rem }
    textarea, #mirror { font: .94rem/2.15 ui-monospace,monospace; white-space: pre-wrap;
      padding: 1.4rem 1rem 1rem; overflow-wrap: break-word; tab-size: 4 }
    #overlay, #mirror, #marks { position: absolute; inset: 0; pointer-events: none }
    #overlay { overflow: hidden; margin: 1px }
    #mirror { color: transparent; height: max-content }
    #marks i { position: absolute; background: currentColor; opacity: .19 }
    #marks b { position: absolute; border-left: 2px solid; height: 1.2rem }
    #marks span { position: absolute; bottom: 100%; color: white; padding: 0 .25rem;
      font: bold .67rem/1.4 system-ui; white-space: nowrap; border-radius: .15rem }
    #people { font-size: .85rem; font-weight: 600 }
    #people span { margin-left: .8rem }
    textarea { display: block; width: 100%; margin: 0;
      border: 1px solid #9caf9f; border-radius: .4rem; resize: vertical; color: #182f2a }
    .hint { font-size: .88rem; color: #52635c; margin-bottom: 1.5rem }
    body > .hint { margin-top: 3rem }
    button { font: inherit; font-weight: 600; color: white; background: #146351;
      border: none; border-radius: .4rem; padding: .7rem 1rem; cursor: pointer }
    button:hover { background: #104637 }
    button:disabled { opacity: .6 }
    [role=alert] { padding: 1rem; color: #753c0d; background: #ffebc7 }
    .option { margin: 1.5rem 0 }
    .option button { width: 9rem }
    meter { flex: 1; min-width: 3rem; height: 2rem }
    #sync { font-size: .9rem; color: #146351 }
    """.
