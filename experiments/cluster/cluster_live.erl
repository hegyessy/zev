%% The relay never grants access. Each site checks its own browser sessions
%% and can withdraw access while the other site or the relay is offline.
-module(cluster_live).
-moduledoc false.
-behaviour(zev_app).
-behaviour(zev_live).
-include_lib("zev_html/include/zev_html.hrl").
-export([start/2, port/0, revoke/0, routes/0, mount/1, handle_info/2, render/1]).

start(Port, Key) when is_integer(Port), Port > 0, is_binary(Key), byte_size(Key) > 0 ->
    ok = application:set_env(?MODULE, key, Key),
    ok = application:set_env(?MODULE, grant, make_ref()),
    Number = integer_to_binary(Port),
    zev:start(?MODULE, #{ip => {127,0,0,1}, port => Port, request_log => false,
        views => false, static => #{include => [fun zev_live:assets/0]},
        sessions => #{store => memory, namespace => <<"cluster_", Number/binary>>,
            origin => <<"http://127.0.0.1:", Number/binary>>, development_http => true}}).

port() -> zev:port(?MODULE).

revoke() ->
    ok = application:set_env(?MODULE, grant, make_ref()),
    zev_events:publish(board_store).

routes() ->
    Browser = [zev:browser()],
    Board = #{~"main" => #{module => ?MODULE, authorize => fun allowed/1}},
    [{post, ~"/board/unlock", Browser, fun unlock/1} |
        zev_live:components(Board, [{get, ~"/board", Browser, fun page/1}])].

allowed(Ctx) ->
    {ok, Current} = application:get_env(?MODULE, grant),
    zev_session:get(board_grant, Ctx) =:= Current.

unlock(#{state := #{form := #{~"key" := Supplied}}}) when is_binary(Supplied) ->
    {ok, Key} = application:get_env(?MODULE, key),
    case byte_size(Key) =:= byte_size(Supplied) andalso crypto:hash_equals(Key, Supplied) of
        true ->
            {ok, Grant} = application:get_env(?MODULE, grant),
            zev_session:renew(#{board_grant => Grant}, zev_http:redirect(~"/board"));
        false -> zev_http:text(403, ~"Invalid board invitation.")
    end;
unlock(_) -> zev_http:text(400, ~"Missing board invitation.").

page(Ctx) ->
    Body = case zev_live:component(Ctx) of
        [] ->
            %% The probe needs a CSRF token even without a preview wrapper.
            Token = zev_session:token(Ctx),
            ?Form(#{action => ~"/board/unlock", method => ~"post", 'data-zev-csrf' => Token}, [
                ?Label([~"Board invitation", ?Input(#{type => ~"password", name => ~"key"})]),
                ?Input(#{type => ~"hidden", name => ~"csrf", value => Token}),
                ?Button(#{type => ~"submit"}, ~"View board")
            ]);
        Preview -> zev_html:raw(Preview)
    end,
    Script = ?Script(#{src => zev_assets:url(Ctx, ~"zev-live.js"), defer => true}, []),
    zev_http:html(200, zev_html:render(?Document(?Html([
        ?Head([?Meta(#{charset => ~"utf-8"}), ?Title(~"Fieldwork board"), Script]),
        ?Body(Body)
    ])))).

mount(#{live := #{connected := Connected}}) ->
    Signal = case Connected of
        true ->
            {ok, Ref, _} = zev_events:subscribe([board_store]),
            Ref;
        false -> undefined
    end,
    {ok, #{signal => Signal, view => cluster_board:read()}}.

handle_info(zev_events_changed, #{signal := Signal} = State) ->
    ok = zev_events:acknowledge(Signal),
    {ok, State#{view := cluster_board:read()}};
handle_info(_, State) -> {ok, State}.

render(#{view := View}) ->
    board:render(#{view => View, role => reader, created => 0, notice => ~""}).
