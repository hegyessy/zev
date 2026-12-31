%% Exercise the page and browser protection with a fresh database.
routes() ->
    zev_web:group([zev:browser()], @@PAGE@@:routes()).

config() ->
    #{views => #{directory => filename:join(code:priv_dir(@@APP@@), "views"), layout => false},
      static => false,
      sessions => #{store => memory, origin => ~"https://resource.test"}}.

browser_journey_test() ->
    zev_store:temporary(@@APP@@_db:models(), fun(Store) ->
        Assign = fun(Ctx, Next) -> Next(Ctx#{store => Store}) end,
        zev_test:with_app(?MODULE, #{middleware => [Assign]}, fun(Client) ->
            Values = #{@@FORM_VALUES@@},
            {New, C1} = zev_test:get(Client, @@PATHS@@:new()),
            Form = zev_test:form(New, @@PATHS@@:index()),
            {#{status := 403}, C2} = zev_test:submit(C1, Form, Values#{~"csrf" => ~"wrong"}),
            {ok, []} = zev_store:all(Store, @@MODEL@@),
            {#{status := 303} = Created, C3} = zev_test:submit(C2, Form, Values),
            {ok, [#{id := Id} = Saved]} = zev_store:all(Store, @@MODEL@@),
            Expected = #{@@FORM_ATTRIBUTES@@},
            ?assertEqual(Expected, maps:with(maps:keys(Expected), Saved)),
            {#{status := 200}, C4} = zev_test:follow(C3, Created, 1),

            URL = @@PATHS@@:show(Id),
            {A, C5} = zev_test:get(C4, @@PATHS@@:edit(Id)),
            {B, C6} = zev_test:get(C5, @@PATHS@@:edit(Id)),
            Left = zev_test:form(A, URL),
            Right = zev_test:form(B, URL),
            {#{status := 422}, C7} = zev_test:submit(C6, Left, Values#{~"revision" => <<>>}),
            {ok, Saved} = zev_store:get(Store, @@MODEL@@, Id),
            {#{status := 303}, C8} = zev_test:submit(C7, Left, Values),
            {ok, Current} = zev_store:get(Store, @@MODEL@@, Id),
            {#{status := 409}, _} = zev_test:submit(C8, Right, Values),
            ?assertEqual({ok, Current}, zev_store:get(Store, @@MODEL@@, Id))
        end)
    end).
