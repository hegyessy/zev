-module(optional_install_tests).
-behaviour(zev_model).
-export([config/0, routes/0, schema/0]).
-include_lib("eunit/include/eunit.hrl").

config() -> #{views => false, static => false}.
routes() ->
    [{get, <<"/settings">>, [zev:browser()], fun(Ctx) ->
        zev_http:json(#{csrf => zev_session:token(Ctx),
            name => zev_session:get(name, Ctx, <<"Anonymous">>)}) end},
     {post, <<"/settings">>, [zev:browser()], fun(#{state := #{form := Form}}) ->
        zev_session:put(name, maps:get(<<"name">>, Form), zev_http:text(<<"Saved">>)) end}].

installed_sessions_test() ->
    {ok, _} = application:ensure_all_started(zev_csrf),
    {ok, Store} = zev_session_memory:start_link(#{}),
    try
        App = zev:compile(?MODULE, #{request_log => false,
            sessions => #{store => {zev_session_memory, Store},
                origin => <<"https://example.test">>, namespace => <<"installed">>}}),
        #{body := Body, cookies := #{<<"__Host-zev_installed">> := {Id, _}}} =
            zev_web:handle(App, zev_web:request(get, <<"/settings">>)),
        #{<<"csrf">> := Token} = json:decode(iolist_to_binary(Body)),
        Cookie = <<"__Host-zev_installed=", Id/binary>>,
        Headers = #{<<"cookie">> => Cookie, <<"origin">> => <<"https://example.test">>,
            <<"content-type">> => <<"application/x-www-form-urlencoded">>},
        ?assertMatch(#{status := 403}, zev_web:handle(App, zev_web:request(post, <<"/settings">>,
            #{headers => Headers, body => <<"csrf=invalid&name=Forged">>}))),
        ?assertMatch(#{status := 200}, zev_web:handle(App, zev_web:request(post, <<"/settings">>,
            #{headers => Headers, body => <<"csrf=", Token/binary, "&name=Ada">>}))),
        #{body := Updated} = zev_web:handle(App, zev_web:request(get, <<"/settings">>, #{headers => Headers})),
        ?assertMatch(#{<<"name">> := <<"Ada">>}, json:decode(iolist_to_binary(Updated)))
    after gen_server:stop(Store) end.

schema() -> #{table => members, fields => #{name => text}}.

installed_data_test() ->
    zev_store:temporary([?MODULE], fun(Store) ->
        {ok, #{id := Id} = Member} = zev_store:create(Store, ?MODULE, #{name => ~"Ada"}),
        {ok, Changed} = zev_store:update(Store, Member, #{name => ~"Ada Byron"}),
        ?assertEqual({error, conflict}, zev_store:update(Store, Member, #{name => ~"Old edit"})),
        ?assertEqual({ok, Changed}, zev_store:get(Store, ?MODULE, Id))
    end).
