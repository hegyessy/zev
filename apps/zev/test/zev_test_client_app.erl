-module(zev_test_client_app).
-behaviour(zev_app).
-export([config/0, routes/0]).

config() -> #{views => false, static => false,
    sessions => #{origin => ~"https://app.test", namespace => ~"client_test"}}.

routes() ->
    Browser = [zev:browser()],
    [{get, ~"/preferences", Browser, fun form/1},
     {post, ~"/preferences", Browser, fun save/1},
     {post, ~"/login", Browser, fun(_) ->
         zev_session:renew(#{name => ~"Signed in"}, zev_http:redirect(~"/preferences")) end},
     {post, ~"/logout", Browser, fun(_) -> zev_session:clear(zev_http:redirect(~"/")) end},
     {get, ~"/store", Browser, fun(#{zev_session := #{config := #{store := {_, Pid}}}}) ->
         zev_http:response(200, #{}, term_to_binary(Pid)) end},
     {get, ~"/", fun(_) -> zev_http:text(~"Public") end}].

form(Ctx) ->
    Token = zev_session:token(Ctx),
    Name = zev_session:get(name, Ctx, <<>>),
    zev_http:html([~"<form action='/preferences' method='post'><input type='hidden' name='csrf' value='",
        Token, ~"'><input type='hidden' name='revision' value='v1'><input name='name'></form><p>",
        Name, ~"</p>"]).

save(#{state := #{form := Form}}) ->
    case maps:get(~"revision", Form) of
        ~"v1" -> zev_session:put(name, maps:get(~"name", Form), zev_http:redirect(~"/preferences"));
        _ -> zev_http:text(409, ~"Conflict")
    end.
