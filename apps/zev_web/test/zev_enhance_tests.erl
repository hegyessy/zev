-module(zev_enhance_tests).
-include_lib("eunit/include/eunit.hrl").

installed_script_test() ->
    {ok, Script} = file:read_file(filename:join(code:priv_dir(zev_web), "zev-forms.js")),
    ?assert(byte_size(Script) > 0),
    ?assertEqual(#{~"zev-forms.js" => Script}, zev_enhance:assets()).

choice_test() ->
    #{type := ~"button", id := Id, 'data-zev-choice' := ~"3"} = zev_enhance:choice(~"person", 3),
    ?assertMatch(#{id := Id}, zev_enhance:choice(~"person", ~"3")),
    ?assertNotEqual(Id, maps:get(id, zev_enhance:choice(~"person", 4))),
    ?assertNotEqual(Id, maps:get(id, zev_enhance:choice(~"editor", 3))),
    ?assertMatch(#{'data-zev-choice' := <<>>}, zev_enhance:choice(~"date", <<>>)).

choice_identity_test() ->
    Value = ~"A: Zoë & Lee",
    #{id := Id, 'data-zev-choice' := Value} = zev_enhance:choice(~"book", Value),
    ?assertEqual(nomatch, binary:match(Id, ~" ")),
    ?assertNotEqual(Id, maps:get(id, zev_enhance:choice(~"book:A", ~" Zoë & Lee"))).

redirect_without_rendering_test() ->
    Render = fun() -> error(unexpected_render) end,
    lists:foreach(fun(Headers) ->
        ?assertEqual(zev_http:redirect(~"/books/1"),
            zev_enhance:saved(context(Headers), ~"/books/1", Render))
    end, [#{}, #{~"zev-form" => ~"check"}, #{~"zev-form" => ~"saved"}]).

inline_save_acknowledges_rendered_form_test() ->
    Ctx = context(#{~"zev-form" => ~"save"}),
    Form = [~"<form>", ~"<output>Saved.</output>", ~"</form>"],
    ?assertMatch(#{status := 200, headers := #{~"zev-form" := ~"saved",
        ~"content-type" := ~"text/html; charset=utf-8"}, body := Form},
        zev_enhance:saved(Ctx, ~"/books/1", fun() -> Form end)).

context(Headers) ->
    Request = zev_web:request(post, ~"/books/1", #{headers => Headers}),
    #{request => Request, params => #{}, state => #{}}.
