-module(fieldnotes).
-moduledoc false.
-behaviour(zev_app).
-export([config/0, children/0, routes/0, action/1, action/2, page/3, layout/3]).

config() ->
    Port = list_to_integer(os:getenv("PORT", "4462")),
    Origin = <<"http://127.0.0.1:", (integer_to_binary(Port))/binary>>,
    #{ip => {127,0,0,1}, port => Port, request_log => false,
      static => #{include => [fun zev_enhance:assets/0, fun zev_live:assets/0]},
      sessions => #{store => memory, origin => Origin, development_http => true}}.

children() ->
    [#{id => book_edits, start => {pg, start_link, [book_edits]}},
     zev_pool:child_spec(catalogue, #{models => [author, book], size => 2,
        database => os:getenv("FIELDNOTES_DATABASE")})].

routes() ->
    [{get, ~"/", fun(_) -> zev_http:redirect(~"/books/1?step=1") end}] ++
    zev_web:group([zev:browser(), fun identify/2], books:routes()) ++
    zev_web:group([zev:browser()], preferences:routes()).

%% The walkthrough keeps one resource across all six versions.
identify(Ctx, Next) ->
    Key = zev_http:param(~"id", Ctx),
    case {re:run(Key, ~B/^[1-9][0-9]{0,17}\z/, [{capture, none}]), zev_http:query(Ctx)} of
        {match, {ok, Params}} ->
            Base = zev_router:path(~"/books/:id", #{~"id" => Key}),
            Step = maps:get(maps:get(~"step", Params, <<>>),
                #{~"1" => 1, ~"2" => 2, ~"3" => 3, ~"5" => 5, ~"6" => 6}, 4),
            State = maps:get(state, Ctx),
            Next(Ctx#{state := State#{id => binary_to_integer(Key), step => Step, base => Base}});
        {match, _} -> zev_http:text(400, ~"Invalid query.");
        _ -> zev_http:text(404, ~"Book not found.")
    end.

action(Ctx) -> action(Ctx, <<>>).
action(#{state := #{base := Base, step := 4}}, Path) -> <<Base/binary, Path/binary>>;
action(#{state := #{base := Base, step := N}}, Path) ->
    <<Base/binary, Path/binary, "?step=", (integer_to_binary(N))/binary>>.

page(#{state := State} = Ctx, Status, Html) ->
    layout(Ctx, Status, (chapter(State))#{editor => {zev_html, Html}}).

layout(Ctx, Status, Data) ->
    Body = zev_view:content(zev_view:fragment(Ctx, ~"layout", Data, #{})),
    zev_http:header(~"content-security-policy",
        ~"default-src 'self'; base-uri 'none'; object-src 'none'; form-action 'self'; frame-ancestors 'none'",
        zev_http:html(Status, Body)).

chapter(#{saved := Saved}) ->
    #{heading => ~"Compare your draft", saved => Saved,
      hint => ~"Saving will replace the copy shown here with the fields below."};
chapter(#{step := Step, base := Base}) ->
    Steps = [{1, ~"Form", ~"Submit to check and save your changes."},
             {2, ~"Check", ~"Check the date as you type. Save still submits the page."},
             {3, ~"Save", ~"Save without leaving the editor."},
             {4, ~"Share", ~"Open another tab and save a different title. Your draft stays here."},
             {5, ~"Team", ~"Let the other editors know when you’re checking the date."},
             {6, ~"Choose", ~"Find an author or use a corrected date. Only Save changes the catalogue."}],
    {_, _, Hint} = lists:keyfind(Step, 1, Steps),
    #{heading => ~"Edit a book", hint => Hint, client => Step > 1,
      steps => [#{number => integer_to_binary(N), label => L, active => N =:= Step}
                || {N, L, _} <- Steps],
      stream => Step >= 4, base => Base, step => Step, team => Step >= 5, choices => Step =:= 6};
chapter(_) ->
    #{heading => ~"Loan preferences", hint => ~"Saved in this browser session.",
      client => true, settings => true}.
