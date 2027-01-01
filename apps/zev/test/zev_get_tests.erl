-module(zev_get_tests).
-include_lib("eunit/include/eunit.hrl").

template_routes_test() ->
    Ref = make_ref(),
    Load = fun(#{request := #{method := Method}, state := #{title := Title}} = Ctx) ->
        self() ! {Ref, Method},
        #{title => Title, name => zev_http:param(~"name", Ctx)}
    end,
    Routes = [
        zev:get(~"/", ~"plain"),
        zev:get(~"/people/:name", ~"person"),
        zev:get(~"/about", ~"greeting", #{title => ~"About", name => ~"A & B"}),
        zev:get(~"/hello/:name", ~"greeting", Load),
        zev:get(~"/status", fun(_) -> zev_http:text(~"ok") end),
        {post, ~"/status", fun(_) -> zev_http:text(201, ~"created") end}
    ],
    Assign = fun(Ctx, Next) -> Next(zev_http:assign(title, ~"Hello", Ctx)) end,
    App = zev_web:compile(Routes, [Assign, views()]),
    ?assertEqual(~"<main>Welcome</main>", body(App, get, ~"/")),
    ?assertEqual(~"<main>A &amp; B</main>", body(App, get, ~"/people/A%20%26%20B")),
    ?assertEqual(~"<main>About A &amp; B</main>", body(App, get, ~"/about")),
    ?assertEqual(~"ok", body(App, get, ~"/status")),
    ?assertMatch(#{status := 201}, zev_web:handle(App, zev_web:request(post, ~"/status"))),
    ?assertMatch(#{status := 204}, zev_web:handle(App, zev_web:request(options, ~"/hello/Ada"))),
    ?assertEqual(~"<main>Hello Ada</main>", body(App, get, ~"/hello/Ada")),
    ?assertEqual(~"<main>Hello Ben</main>", body(App, head, ~"/hello/Ben")),
    ?assertEqual([~"GET", ~"HEAD"], calls(Ref)).

explicit_and_short_routes_test() ->
    Path = ~"/people/:name",
    Handler = zev_view:page(~"person"),
    Request = zev_web:request(get, ~"/people/Ada"),
    Run = fun(Route) -> zev_web:handle(zev_web:compile([Route], [views()]), Request) end,
    Expected = Run({get, Path, Handler}),
    ?assertMatch(#{status := 200}, Expected),
    ?assertEqual(Expected, Run(zev:get(Path, Handler))),
    ?assertEqual(Expected, Run(zev:get(Path, ~"person"))).

bad_data_test() ->
    App = zev_web:compile([zev:get(~"/", ~"plain", fun(_) -> invalid end)], [views()]),
    ?assertMatch(#{status := 500}, zev_web:handle(App, zev_web:request(get, ~"/"))).

views() ->
    Templates = #{~"plain" => bbmustache:parse_binary(~"Welcome"),
        ~"person" => bbmustache:parse_binary(~"{{params.name}}"),
        ~"greeting" => bbmustache:parse_binary(~"{{data.title}} {{data.name}}"),
        ~"layout" => bbmustache:parse_binary(~"<main>{{{content}}}</main>")},
    zev_view:middleware(#{engine => mustache, layout => ~"layout",
        engines => #{mustache => {zev_mustache, #{templates => Templates}}}}).

body(App, Method, Path) ->
    #{status := 200, body := Body} = zev_web:handle(App, zev_web:request(Method, Path)),
    iolist_to_binary(Body).

calls(Ref) ->
    receive {Ref, Method} -> [Method | calls(Ref)] after 0 -> [] end.

json_file_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-json-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Ebin = filename:join(Root, "sample_site/ebin"),
    File = filename:join(Root, "sample_site/priv/data/jobs.json"),
    ok = filelib:ensure_dir(File),
    ok = file:make_dir(Ebin),
    true = code:add_patha(Ebin),
    try
        Read = fun() -> zev:json_file(sample_site, ~"data/jobs.json") end,
        ?assertError({json_file, sample_site, _, enoent}, Read()),
        ok = file:write_file(File, ~B|[{"name":"Zoë"}]|),
        ?assertEqual([#{~"name" => ~"Zoë"}], Read()),
        ok = file:write_file(File, ~"broken"),
        ?assertError({json_file, sample_site, _, invalid_json}, Read()),
        ?assertError({json_file, sample_site, _, unsafe_path}, zev:json_file(sample_site, ~"../data"))
    after
        code:del_path(Ebin),
        file:del_dir_r(Root)
    end.

method_helpers_test() ->
    Handler = fun(_) -> zev_http:text(~"ok") end,
    Methods = [put, patch, delete],
    App = zev_web:compile([zev:M(~"/resource", Handler) || M <- Methods]),
    [?assertMatch(#{status := 200}, zev_web:handle(App, zev_web:request(M, ~"/resource"))) || M <- Methods],
    [?assertError(function_clause, zev:M("/bad", Handler)) || M <- [get, post | Methods]],
    ?assertError(function_clause, zev:get("/bad", ~"page", #{})).
