-module(zev_collections_tests).
-include_lib("eunit/include/eunit.hrl").
-export([routes/0, get/1, render/1]).

routes() -> [{get, ~"/", fun(_) -> zev_http:text(~"Existing home") end}].
get(Ctx) ->
    {ok, #{data := Posts}} = zev_content:list(Ctx, posts, #{}),
    {render, #{posts => Posts}}.
render(#{data := #{posts := Posts}}) ->
    [maps:get(url, Post) || Post <- Posts].

collection_assembly_and_config_roundtrip_test() -> with_collection(fun(Root, Options) ->
    Config = zev:config(?MODULE, Options),
    ?assertEqual(maps:get(content, Options), maps:get(content, Config)),
    zev_test:with_app(?MODULE, Config, fun(Client) ->
        ?assertEqual(~"Existing home", body(Client, ~"/")),
        ?assertEqual(~"/journal/welcome/", body(Client, ~"/journal")),
        ?assertNotEqual(nomatch, binary:match(body(Client, ~"/journal/welcome/"), ~"Hello"))
    end),
    Inventory = zev:routes(?MODULE, Options),
    ?assert(lists:member(#{method => ~"GET", path => ~"/journal"}, Inventory)),
    ?assert(lists:member(#{method => ~"GET", path => ~"/journal/:entry/"}, Inventory)),
    #{content := #{posts := Collection}} = Options,
    Renamed = Options#{content => #{posts => Collection#{path => ~"/news/:post"}}},
    App = zev:compile(?MODULE, Renamed),
    Client = zev_test:new(App, ~"https://app.test"),
    ?assertEqual(~"/news/welcome/", body(Client, ~"/news")),
    ?assertMatch({#{status := 404}, _}, zev_test:get(Client, ~"/journal")),
    %% Collection roots must not escape priv through an intermediate symlink.
    ok = file:make_symlink(".", filename:join(Root, "alias")),
    Bad = Collection#{directory => <<(maps:get(directory, Collection))/binary, "/alias">>},
    ?assertError({invalid_content_directory, _},
        zev:compile(?MODULE, Options#{content => #{posts => Bad}}))
end).

collection_reload_is_atomic_and_watches_its_directory_test() -> with_collection(fun(Root, Options) ->
    {ok, _} = zev:start(?MODULE, Options#{port => 0}),
    try
        {ok, Dirs} = zev_resources:directories(?MODULE),
        ?assert(lists:member(Root, Dirs)),
        Before = persistent_term:get({zev_resources, ?MODULE}),
        %% Asking what to watch must not validate fresh files or kill the owner.
        ok = file:rename(Root, Root ++ "-saved"),
        ok = file:make_symlink(Root ++ "-saved", Root),
        try
            ?assertMatch({ok, _}, zev_resources:directories(?MODULE)),
            ?assertMatch({error, {error, {invalid_content_directory, _}}},
                zev:reload_resources(?MODULE)),
            ?assertEqual(Before, persistent_term:get({zev_resources, ?MODULE}))
        after file:delete(Root), file:rename(Root ++ "-saved", Root) end,
        ok = file:write_file(filename:join(Root, "welcome.md"),
            ~"---\ntitle: Broken\ndate: 2026-02-30\n---\nChanged"),
        ?assertMatch({error, {error, {content_prepare_failed, posts,
            {invalid_content_date, _, _, _}}}}, zev:reload_resources(?MODULE)),
        ?assertEqual(Before, persistent_term:get({zev_resources, ?MODULE})),
        ok = file:write_file(filename:join(Root, "second.md"), ~"# Second"),
        ok = file:write_file(filename:join(Root, "welcome.md"), ~"# Recovered"),
        ok = zev:reload_resources(?MODULE),
        {_, Updated} = persistent_term:get({zev_resources, ?MODULE}),
        ?assertNotEqual(Before, persistent_term:get({zev_resources, ?MODULE})),
        ?assertNotEqual(nomatch, binary:match(body(zev_test:new(Updated, ~"https://app.test"),
            ~"/journal/welcome/"), ~"Recovered"))
    after zev:stop(?MODULE) end
end).

collection_configuration_errors_test() ->
    Collection = #{directory => ~"priv/posts", path => ~"/journal/:entry"},
    [?assertError({invalid_option, content, directory, expected_relative_priv_directory},
        zev:config(?MODULE, #{content => #{posts => Collection#{directory => Path}}})) ||
        Path <- [~"/tmp/posts", ~"posts", ~"priv/../posts", ~"priv", ~"priv//posts", ~"priv/posts\\other"]],
    [?assertError({invalid_option, content, Alias, renderer_alias_conflict},
        zev:config(?MODULE, #{content => #{Alias => Collection}})) || Alias <- [mustache]],
    ?assertError({invalid_option, content, posts, renderer_alias_conflict},
        zev:config(?MODULE, #{content => #{posts => Collection}, views => #{engine => posts}})),
    ?assertError({invalid_option, content, posts, renderer_alias_conflict},
        zev:config(?MODULE, #{content => #{posts => Collection},
            views => #{engines => #{posts => {zev_mustache, #{}}}}})),
    ?assertError({invalid_option, content, views, required},
        zev:config(?MODULE, #{content => #{posts => Collection}, views => false})),
    ?assertEqual(#{}, maps:get(content, zev:config(?MODULE, #{views => false}))).

with_collection(Fun) ->
    Name = "collection-" ++ integer_to_list(erlang:unique_integer([positive])),
    Root = filename:join(zev_config:priv_dir(?MODULE), Name),
    ok = filelib:ensure_dir(filename:join(Root, "welcome.md")),
    ok = file:write_file(filename:join(Root, "welcome.md"),
        ~"---\ntitle: Welcome\ndate: 2026-01-01\n---\n# Hello"),
    Options = #{request_log => false, startup_log => false, static => false,
        content => #{posts => #{directory => list_to_binary("priv/" ++ Name),
            path => ~"/journal/:entry", index => ?MODULE}}},
    try Fun(Root, Options) after file:del_dir_r(Root) end.

body(Client, Path) ->
    {#{status := 200} = Response, _} = zev_test:get(Client, Path),
    zev_test:body(Response).
