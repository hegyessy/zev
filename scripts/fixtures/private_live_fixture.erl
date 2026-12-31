%% Disposable browser fixture: verified passwords and explicit record grants.
%% Not installed in generated apps or releases; controls exist only on disk.
-module(private_live_fixture).
-behaviour(zev_app).
-export([config/0, children/0, routes/0, home/1, signin/1, logout/1, renew/1,
    authorized/1, security/2, layout/2, mount/1, handle_event/3, handle_info/2,
    render/1, driver/1]).

config() ->
    #{ip => {127,0,0,1}, port => list_to_integer(os:getenv("PORT")), views => false,
      middleware => [fun security/2],
      static => #{include => [fun zev_live:assets/0]},
      sessions => #{store => {private_live_store, private_live_sessions},
          origin => list_to_binary(os:getenv("PRIVATE_LIVE_ORIGIN"))}}.
children() ->
    [#{id => private_live_store, start => {private_live_store, start_link, []}},
     zev_session_memory:child_spec(#{name => private_live_sessions,
         idle_timeout_ms => 20000, absolute_timeout_ms => 120000})].
routes() ->
    Browser = [zev:browser()],
    Protected = fun(Module) -> #{module => Module, authorize => fun authorized/1} end,
    Components = #{~"todos" => Protected(?MODULE), ~"summary" => Protected(private_live_summary)},
    [{get, ~"/", Browser, fun home/1},
     {post, ~"/signin", Browser, fun signin/1},
     {post, ~"/logout", Browser, fun logout/1},
     {post, ~"/renew", Browser, fun renew/1}] ++
    zev_live:components(Components, [
        {get, ~"/todos/:record", [zev:browser(), fun require_record/2], fun todos/1}
    ]).
require_record(Ctx, Next) ->
    case authorized(Ctx) of
        true -> Next(Ctx);
        false -> zev_http:text(403, ~"Access denied.")
    end.
todos(Ctx) ->
    Body = [zev_live:component(Ctx, ~"todos"), zev_live:component(Ctx, ~"summary")],
    zev_http:html(layout(Body, Ctx)).
home(Ctx) ->
    zev_http:html(layout(zev_html:render(e(form, #{method => ~"post", action => ~"/signin"}, [
        csrf(Ctx),
        e(label, #{}, [~"Username", v(input, #{name => ~"username"})]),
        e(label, #{}, [~"Password", v(input, #{name => ~"password", type => ~"password"})]),
        e(button, #{}, [~"Sign in"])])), Ctx)).
signin(#{state := #{form := Fields}}) ->
    Actor = maps:get(~"username", Fields, ~""),
    Password = maps:get(~"password", Fields, ~""),
    Expected = case Actor of
        ~"alice" -> ~"AC783EA3D99FE19EF167C00C78B3F890C1E4D6DDB186F359C75F98C302039147";
        ~"bob" -> ~"3C9DA1D48C32F1FA83BA31973BCDED156A2F30E897B9F14BC41D1A34F716B5DA";
        _ -> undefined
    end,
    Hash = binary:encode_hex(crypto:pbkdf2_hmac(sha256, Password,
        ~"private-live-fixture", 10000, 32)),
    case Hash =:= Expected of
        true -> zev_session:renew(#{actor => Actor},
            zev_http:redirect(<<"/todos/", Actor/binary>>));
        false -> zev_http:text(401, ~"Invalid credentials.")
    end.
logout(_) -> zev_session:clear(zev_http:redirect(~"/")).
renew(Ctx) -> zev_session:renew(#{actor => zev_session:get(actor, Ctx)}, zev_http:text(~"Renewed")).
authorized(Ctx) ->
    private_live_store:allowed(zev_session:get(actor, Ctx, undefined), zev_http:param(~"record", Ctx)).
security(Ctx, Next) -> zev_http:header(~"content-security-policy",
    ~"default-src 'self'; script-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'", Next(Ctx)).
layout(Body, Ctx) ->
    zev_html:render([zev_html:raw(~"<!doctype html>"), e(html, #{lang => ~"en"}, [
        e(head, #{}, [e(title, #{}, [~"Private todos"]),
            e(script, #{src => zev_assets:url(Ctx, ~"zev-live.js"), defer => true}, [])]),
        e(body, #{}, [e(label, #{}, [~"Unrelated draft", v(input, #{id => ~"outside-draft"})]),
            e(form, #{method => ~"post", action => ~"/logout"}, [csrf(Ctx), e(button, #{}, [~"Sign out"])]),
            zev_html:raw(Body)])])]).
csrf(Ctx) -> v(input, #{type => ~"hidden", name => ~"csrf", value => zev_session:token(Ctx)}).
mount(Ctx) ->
    Record = zev_http:param(~"record", Ctx),
    case maps:get(connected, maps:get(live, Ctx)) of
        true -> ok = private_live_store:subscribe(Record);
        false -> ok
    end,
    {ok, #{actor => zev_session:get(actor, Ctx), record => Record,
        todos => private_live_store:read(Record)}}.
handle_event(~"add", #{~"title" := Title}, #{actor := Actor, record := Record} = S)
        when is_binary(Title), byte_size(Title) > 0, byte_size(Title) =< 100 ->
    ok = private_live_store:change(Actor, Record, {add, Title}),
    handle_info(refresh, S);
handle_event(~"complete", #{~"id" := Id}, #{actor := Actor, record := Record} = S) ->
    ok = private_live_store:change(Actor, Record, {complete, Id}),
    handle_info(refresh, S);
handle_event(_, _, S) -> {ok, S}.
handle_info(_, #{record := Record} = S) -> {ok, S#{todos := private_live_store:read(Record)}}.
render(#{record := Record, todos := Todos}) ->
    zev_html:render(e(main, #{id => ~"private-todos"}, [
        e(h1, #{}, [~"Private todos: ", Record]),
        e(form, #{id => ~"add-todo", 'data-zev-submit' => ~"add"}, [v(input, #{id => ~"todo-title", name => ~"title", 'aria-label' => ~"Todo title"}),
            e(button, #{}, [~"Add todo"])]),
        e(ul, #{}, [e(li, #{}, [e(span, #{}, [Title]),
            case Done of true -> ~" completed";
                false -> e(form, #{id => <<"complete-", Id/binary>>, 'data-zev-submit' => ~"complete"}, [v(input, #{type => ~"hidden", name => ~"id", value => Id}), e(button, #{}, [~"Complete ", Title])]) end])
            || #{id := Id, title := Title, done := Done} <- Todos])])).
e(Tag, Attrs, Body) -> zev_html:element(Tag, Attrs, Body).
v(Tag, Attrs) -> zev_html:void(Tag, Attrs).

driver(Path) -> spawn(fun() -> control(Path) end).
control(Path) ->
    case file:read_file(Path) of
        {ok, Bytes} ->
            ok = file:delete(Path),
            #{~"id" := Id, ~"op" := Op} = json:decode(Bytes),
            Result = private_live_store:command(Op),
            ok = file:write_file(Path ++ ".reply.tmp", json:encode(#{id => Id, result => Result})),
            ok = file:rename(Path ++ ".reply.tmp", Path ++ ".reply");
        {error, enoent} -> ok
    end,
    receive stop -> ok after 25 -> control(Path) end.
