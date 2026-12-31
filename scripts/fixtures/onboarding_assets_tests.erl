%% Exercise the static-assets guide's exact files in a CLI-generated app.
-module(fieldnotes_assets_tests).
-include_lib("eunit/include/eunit.hrl").

assets_test_() ->
    [{binary_to_list(Prefix), fun() -> assets(Prefix) end} ||
        Prefix <- [<<"/static">>, <<"/assets">>]].

assets(Prefix) ->
    App = zev:compile(fieldnotes, #{port => 0, sessions => false, static => #{prefix => Prefix}}),
    #{status := 200, body := Body0} = zev_web:handle(App, zev_web:request(get, <<"/">>)),
    Body = iolist_to_binary(Body0),
    lists:foreach(fun(Link) ->
        ?assertNotEqual(nomatch, binary:match(Body, Link))
    end, [<<"href=\"", Prefix/binary, "/site.css\"">>,
          <<"src=\"", Prefix/binary, "/site.js\" defer">>,
          <<"src=\"", Prefix/binary, "/images/notebook.svg\"">>,
          <<"id=\"hello-button\"">>, <<"id=\"browser-message\"">>]),
    lists:foreach(fun({Name, Type}) ->
        Path = <<Prefix/binary, "/", Name/binary>>,
        Response = zev_web:handle(App, zev_web:request(get, Path)),
        ?assertMatch(#{status := 200, headers := #{<<"content-type">> := Type}}, Response),
        File = filename:join([code:priv_dir(fieldnotes), "static", binary_to_list(Name)]),
        {ok, Expected} = file:read_file(File),
        ?assertEqual(Expected, iolist_to_binary(maps:get(body, Response))),
        Tag = maps:get(<<"etag">>, maps:get(headers, Response)),
        ?assertMatch(#{status := 304, body := <<>>}, zev_web:handle(App,
            zev_web:request(get, Path, #{headers => #{<<"if-none-match">> => Tag}}))),
        Compressed = zev_web:handle(App, zev_web:request(get, Path,
            #{headers => #{<<"accept-encoding">> => <<"gzip">>}})),
        case maps:get(<<"content-encoding">>, maps:get(headers, Compressed), identity) of
            <<"gzip">> -> ?assertEqual(Expected, zlib:gunzip(maps:get(body, Compressed)));
            identity -> ?assertEqual(Expected, maps:get(body, Compressed))
        end
    end, [{<<"site.css">>, <<"text/css; charset=utf-8">>},
          {<<"site.js">>, <<"text/javascript; charset=utf-8">>},
          {<<"images/notebook.svg">>, <<"image/svg+xml">>}]).
