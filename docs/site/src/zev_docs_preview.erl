%% An artifact-only file server using the framework's ordinary public APIs.
-module(zev_docs_preview).
-export([start/3]).

start(Directory, Prefix, Port) ->
    App = app(Directory, Prefix),
    {ok, _} = application:ensure_all_started(zev_web),
    Name = {?MODULE, make_ref()},
    {ok, _} = zev_cowboy:start(Name, App, #{ip => {127, 0, 0, 1}, port => Port}),
    {_, BoundPort} = zev_cowboy:addr(Name),
    {Name, BoundPort}.

app(Directory, Prefix) ->
    %% Prefix validation and normalization remain the router's responsibility.
    Root = zev_router:path(Prefix, <<"/">>, #{}),
    Base = binary:part(Root, 0, byte_size(Root) - 1),
    true = filelib:is_regular(filename:join(Directory, "index.html")),
    Files = zev_assets:routes(#{directory => Directory, prefix => Base,
        max_bytes => 16777216, compress => true}),
    Indexes = lists:flatmap(fun index_routes/1, Files),
    zev_web:compile(Files ++ Indexes).

index_routes({get, Path, Handler}) ->
    case filename:basename(Path) of
        <<"index.html">> ->
            Canonical = binary:part(Path, 0, byte_size(Path) - byte_size(<<"index.html">>)),
            Page = {get, Canonical, Handler},
            case Canonical of
                <<"/">> -> [Page];
                _ ->
                    Bare = binary:part(Canonical, 0, byte_size(Canonical) - 1),
                    Redirect = fun(#{request := #{query_string := Query}}) ->
                        Location = case Query of
                            <<>> -> Canonical;
                            _ -> <<Canonical/binary, "?", Query/binary>>
                        end,
                        zev_http:response(308, #{<<"location">> => Location}, <<>>)
                    end,
                    [Page, {get, Bare, Redirect}]
            end;
        _ -> []
    end.
