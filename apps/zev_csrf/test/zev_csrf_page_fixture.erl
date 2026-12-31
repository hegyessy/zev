-module(zev_csrf_page_fixture).
-export([get/1, render/1]).
get(#{state := #{fail_render := true}}) -> zev_session:put(team, corrupted, {render, #{fail => true}});
get(_) -> zev_session:put(team, design, {render, #{}}).
render(#{data := #{fail := true}}) -> error(render_failed);
render(#{state := #{csrf := Token}}) -> [<<"<input name=csrf value=\"">>, Token, <<"\">">>].
