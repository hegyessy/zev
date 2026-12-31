-module(zev_diagnostics_fixture).
-behaviour(zev_page).
-export([get/1, show/1, render/1, only_ok/1]).

get(#{state := #{mode := page} = State}) -> maps:get(required, State);
get(_Ctx) -> {render, #{}}.

show(Ctx) -> ?MODULE:get(Ctx).

render(#{state := #{mode := render} = State}) -> maps:get(required, State);
render(#{state := #{mode := template}} = Ctx) -> zev_view:template(Ctx, <<"secret-template-name">>);
render(#{state := #{mode := invalid_layout}}) -> zev_view:view(<<"page">>, #{layout => [~"secret-layout-name"]});
render(_) -> <<"page">>.

only_ok(ok) -> ok.
