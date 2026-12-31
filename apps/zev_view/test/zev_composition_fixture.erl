-module(zev_composition_fixture).
-behaviour(zev_renderer).
-export([render/3]).

render(<<"inspect">>, Ctx, #{inspect := Inspect}) -> Inspect(Ctx);
render(<<"cycle">>, Ctx, #{other := Other} = Options) ->
    zev_view:content(fragment(Ctx, <<"cycle">>, #{engine => Other}, Options));
render(<<"depth/", N/binary>>, Ctx, #{engine := Engine} = Options) ->
    Next = integer_to_binary(binary_to_integer(N) + 1),
    zev_view:content(fragment(Ctx, <<"depth/", Next/binary>>, #{engine => Engine}, Options));
render(<<"siblings">>, Ctx, Options) ->
    [zev_view:content(fragment(Ctx, <<"leaf">>, #{}, Options)),
     zev_view:content(fragment(Ctx, <<"leaf">>, #{}, Options))];
render(<<"leaf">>, _, _) -> <<"leaf">>.

fragment(Ctx, Name, Options, #{explicit := true}) ->
    zev_view:fragment(Ctx, Name, #{}, Options);
fragment(Ctx, Name, Options, _) -> zev_view:fragment(Ctx, Name, Options).
