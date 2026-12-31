-module(zev_dev_fixture).
-behaviour(zev_app).
-behaviour(gen_server).
-export([config/0, routes/0, children/0, start_link/0, init/1, handle_call/3, handle_cast/2]).

config() ->
    {ok, {Root, Format}} = application:get_env(zev_dev, fixture_directory),
    Directory = fun(Name) ->
        Path = filename:join([Root, "priv", Name]),
        case Format of binary -> unicode:characters_to_binary(Path); list -> Path end
    end,
    Config = #{port => 0, startup_log => false, request_log => false,
        views => #{directory => Directory("views")},
        static => #{directory => Directory("static"), public_directory => Directory("public")}},
    case application:get_env(zev_dev, fixture_manifest) of
        {ok, Manifest} -> Config#{asset_manifest => Manifest};
        undefined -> Config
    end.
routes() -> [{get, <<"/">>, fun(_) -> zev_http:text(<<"ready">>) end}].
children() -> [#{id => state, start => {?MODULE, start_link, []}}].
start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
init([]) -> {ok, make_ref()}.
handle_call(state, _, State) -> {reply, State, State}.
handle_cast(_, State) -> {noreply, State}.
