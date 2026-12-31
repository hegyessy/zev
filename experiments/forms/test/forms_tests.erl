-module(forms_tests).
-include_lib("eunit/include/eunit.hrl").

-define(ORIGIN, ~"https://forms.test").
-define(BOOK, ~"/books/1").

stages_test() ->
    client(fun(C0) ->
        lists:foldl(fun({URL, Action, Features}, C) ->
            {#{status := 200} = Page, Next} = zev_test:get(C, URL),
            #{method := post, fields := #{~"csrf" := _, ~"revision" := _}} =
                zev_test:form(Page, Action),
            Markers = [~"zev-forms.js", ~"data-zev-check", ~"data-zev-submit", ~"data-zev-stream"],
            ?assertEqual(lists:sublist(Markers, Features), [M || M <- Markers, has(Page, M)]),
            ?assertEqual(Features >= 3, has(Page, ~"data-zev-revision")),
            ?assertNot(has(Page, ~"zev-live.js")),
            Next
        end, C0, [{~"/books/1?step=1", ~"/books/1?step=1", 0},
                  {~"/books/1?step=2", ~"/books/1?step=2", 2},
                  {~"/books/1?step=3", ~"/books/1?step=3", 3},
                  {?BOOK, ?BOOK, 4}])
    end).

independent_components_test() ->
    client(fun(C0) ->
        URL = ~"/books/1?step=5",
        {#{status := 200} = Page, C} = zev_test:get(C0, URL),
        ?assert(has(Page, ~"zev-live.js")),
        ?assert(has(Page, ~"data-zev-live data-zev-region=\"tabs\"")),
        ?assert(has(Page, ~"data-zev-live data-zev-region=\"date\"")),
        ?assert(has(Page, ~"data-zev-live data-zev-region=\"copy\"")),
        ?assertNot(has(Page, ~"data-zev-stream")),
        ?assertEqual([], pg:which_groups(book_edits)),
        {#{status := 200} = Card, _} = zev_test:get(C, ~"/books/1/card"),
        ?assert(has(Card, ~"data-zev-live data-zev-region=\"main\"")),
        ?assertNot(has(Card, ~"zev-forms.js")),
        F = zev_test:form(Page, URL),
        {#{status := 422} = Invalid, _} = post(C, URL, F, #{~"published" => ~"invalid"}, native),
        ?assert(has(Invalid, ~"data-zev-live")),
        ?assert(has(Invalid, ~"Enter a real date")),
        {#{status := 303, headers := #{~"location" := URL}}, _} =
            post(C, URL, F, #{~"title" => ~"A native save"}, native),
        ?assertEqual([], pg:which_groups(book_edits))
    end).

%% A live subscription belongs to its process until it exits.
author_search_test_() -> {spawn, fun author_search/0}.

author_search() ->
    client(fun(_) ->
        {ok, Mounted} = author_search:mount(#{live => #{connected => true}}),
        Start = iolist_to_binary(author_search:render(Mounted)),
        ?assertMatch({_, _}, binary:match(Start, ~"Mira Bell")),
        ?assertMatch({_, _}, binary:match(Start, ~"Showing the first four.")),
        {ok, Found} = author_search:handle_event(~"search", #{~"query" => ~"cHeN"}, Mounted),
        Match = iolist_to_binary(author_search:render(Found)),
        ?assertEqual(nomatch, binary:match(Match, ~"Mira Bell")),
        ?assertEqual(nomatch, binary:match(Match, ~"Showing the first four.")),
        ?assertMatch({_, _}, binary:match(Match, ~"Mira Chen · Historian")),
        ?assertMatch({_, _}, binary:match(Match, ~"Mira Chen · Poet")),
        ?assertMatch({ok, Found}, author_search:handle_event(~"search", #{~"query" => [1]}, Found))
    end).

author_without_id_test() ->
    Row = #{name => ~"Mira Chen", description => ~"Poet"},
    State = #{csrf => ~"test", base => ?BOOK, step => 4, authors => [Row]},
    Draft = book:check(#{~"title" => ~"Book"}),
    Search = #{query => ~"Chen", results => {ok, #{rows => [Row], next => done}}},
    ?assertError({badmatch, Row}, book_form:render(#{state => State}, Draft, ~"1", ready)),
    ?assertError({badmatch, Row}, author_search:render(Search)).

author_reference_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        #{fields := #{~"revision" := R}} = F,
        Start = read(),
        {ok, #{rows := [#{id := I}, #{id := P}]}} = books:authors(~"Chen"),
        Poet = integer_to_binary(P),
        Draft = #{~"title" => ~"Glass & Leaves", ~"author_id" => Poet,
                  ~"author" => ~"A bogus label", ~"query" => ~"A search term"},
        {#{status := 422} = Retry, _} = post(C, ?BOOK, F,
            Draft#{~"published" => ~"2025-02-29"}, native),
        ?assert(has(Retry, <<"selected value=\"", Poet/binary, "\">Mira Chen · Poet"/utf8>>)),
        ?assertEqual(R, revision(Retry)),
        ?assertEqual(Start, read()),
        {#{status := 200}, C1} = post(C, ?BOOK, F, Draft, ~"save"),
        #{author_id := P} = read(),
        {#{status := 200} = Card, _} = zev_test:get(C1, ~"/books/1/card"),
        ?assert(has(Card, ~"Mira Chen · Poet")),
        ?assertNot(has(Card, ~"A bogus label")),
        {#{status := 409}, _} = post(C1, ?BOOK, F, Draft#{~"author_id" => integer_to_binary(I)}, native),
        {Edit, C2} = form(C1, ?BOOK),
        {#{status := 303}, C3} = post(C2, ?BOOK, Edit, #{~"title" => ~"Keep the poet"}, native),
        ?assertEqual(P, maps:get(author_id, read())),
        {Clear, C4} = form(C3, ?BOOK),
        {#{status := 303}, _} = post(C4, ?BOOK, Clear,
            #{~"title" => ~"No author", ~"author_id" => <<>>}, native),
        ?assertEqual(null, maps:get(author_id, read()))
    end).

missing_author_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        Start = read(),
        #{fields := #{~"revision" := R}} = F,
        {ok, #{id := Id} = A} = zev_pool:run(catalogue, fun(Db) ->
            author:create(Db, ~"Jo & Kit", ~"Editors")
        end),
        Draft = #{~"title" => ~"Unpublished draft", ~"author_id" => integer_to_binary(Id)},
        ok = zev_pool:run(catalogue, fun(Db) -> zev_store:delete(Db, A) end),
        [begin
            {#{status := 422} = Bad, _} = post(C, ?BOOK, F, Draft, Mode),
            ?assert(has(Bad, ~"This author is no longer available")),
            ?assert(has(Bad, ~"Unavailable author")),
            ?assert(has(Bad, ~"Unpublished draft")),
            ?assertEqual(R, revision(Bad))
        end || Mode <- [native, ~"save"]],
        [begin
            {#{status := 422} = Bad, _} = post(C, ?BOOK, F, Draft#{~"author_id" => V}, native),
            ?assert(has(Bad, ~"Choose an author from the catalogue"))
        end || V <- [~"0", ~"-1", ~"Mira Chen", ~"9223372036854775808"]],
        ?assertEqual(Start, read())
    end).

native_lookup_test() ->
    client(fun(C0) ->
        URL = ~"/books/1/authors",
        {F, C} = form(C0, ?BOOK),
        #{fields := #{~"revision" := R}} = F,
        Draft = #{~"title" => ~"<Unfinished>", ~"author_id" => ~"1", ~"published" => ~"bad"},
        Start = read(),
        {#{status := 200} = Page, C1} = post(C, URL, F, Draft, ~"find"),
        Search = zev_test:form(Page, URL),
        ?assertNot(has(Page, ~"<script")),
        {#{status := 200} = Matches, C2} = post(C1, URL, Search, #{~"query" => ~"poet"}, native),
        ?assert(has(Matches, ~"Mira Chen · Poet")),
        ?assertNot(has(Matches, ~"Historian")),
        {#{status := 200} = Picked, _} = post(C2, URL, zev_test:form(Matches, URL), #{~"pick" => ~"3"}, native),
        ?assert(has(Picked, ~"selected value=\"3\">Mira Chen · Poet")),
        ?assert(has(Picked, ~"&lt;Unfinished&gt;")),
        ?assert(has(Picked, ~"value=\"bad\"")),
        ?assertEqual(R, revision(Picked)),
        ?assertEqual(Start, read())
    end).

saved_date_is_fixed_before_delivery_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        #{values := #{published := Before}} = book:form(read()),
        Ctx = #{live => #{connected => true}, state => #{id => 1}},
        {ok, Idle} = date_check:mount(Ctx),
        {ok, Unavailable} = held(fun() -> date_check:handle_event(~"start", #{}, Idle) end),
        ?assertEqual(#{checking => none}, date_check:outputs(Unavailable)),
        ?assertEqual([], pg:get_members(book_edits, {date, 1})),
        {ok, Checking} = date_check:handle_event(~"start", #{~"published" => ~"draft"}, Unavailable),
        #{checking := {published, Before} = Watch} = date_check:outputs(Checking),
        %% Save before the receiving component even exists.
        {#{status := 303}, _} = post(C, ?BOOK, F,
            #{~"published" => ~"2026-01-13", ~"title" => ~"<New title>"}, native),
        {ok, Checking} = date_check:handle_event(~"start", #{}, Checking),
        {ok, Copy} = saved_copy:mount(Ctx),
        {ok, Delayed} = held(fun() -> saved_copy:handle_info({input, watch, Watch}, Copy) end),
        ?assertEqual(~"Waiting for the saved copy…", saved_copy:render(Delayed)),
        {ok, Updated} = saved_copy:handle_info(retry, Delayed),
        Html = iolist_to_binary(saved_copy:render(Updated)),
        [?assertNotEqual(nomatch, binary:match(Html, Text)) ||
            Text <- [~"date-change", Before, ~"2026-01-13", ~"&lt;New title&gt;"]],
        {ok, Done} = date_check:handle_event(~"done", #{}, Checking),
        ?assertEqual([], pg:get_members(book_edits, {date, 1})),
        ?assertEqual(#{checking => none}, date_check:outputs(Done)),
        {ok, Clear} = saved_copy:handle_info({input, watch, none}, Updated),
        ?assertEqual(~"&lt;New title&gt;", iolist_to_binary(saved_copy:render(Clear)))
    end).

redirect_during_reader_burst_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        {#{status := 303, headers := #{~"location" := Location}}, Next} =
            post(C, ?BOOK, F, #{~"title" => ~"New edition"}, native),
        {Page, _} = during_burst(fun() -> zev_test:get(Next, Location) end),
        ?assertEqual(200, maps:get(status, Page)),
        ?assert(has(Page, ~"New edition"))
    end).

author_lookup_during_reader_burst_test() ->
    {ok, #{rows := Authors}} = during_burst(fun() -> books:authors(~"Chen") end),
    ?assertEqual([~"Historian", ~"Poet"], [D || #{description := D} <- Authors]).

%% Release both connections as soon as the first read encounters a full pool.
during_burst(Read) ->
    Parent = self(), Ref = make_ref(),
    Waiting = fun
        (_, {in, {'$gen_call', _, {wait, _}}}, _) -> Parent ! Ref, done;
        (State, _, _) -> State
    end,
    held(fun() ->
        ok = sys:install(catalogue, {Waiting, []}),
        try
            spawn_link(fun() -> Parent ! {Ref, Read()} end),
            receive Ref -> ok after 1000 -> error(expected_waiting_read) end
        after sys:remove(catalogue, Waiting) end
    end),
    receive {Ref, Result} -> Result after 1000 -> error(missing_read) end.

check_without_a_connection_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        Before = read(),
        held(fun() ->
            {#{status := 503}, _} = zev_test:get(C, ?BOOK),
            {#{status := 404}, _} = zev_test:get(C, ~"/books/nope"),
            {#{status := 200} = Checked, _} = post(C, ~"/books/1/check", F,
                #{~"title" => ~"Draft", ~"published" => ~"2025-02-29"}, ~"check"),
            ?assert(has(Checked, ~"2025-02-29")),
            ?assert(has(Checked, ~"Enter a real date")),
            {#{status := 422}, _} = post(C, ?BOOK, F,
                #{~"title" => ~"Draft", ~"published" => ~"2025-02-29"}, native),
            {#{status := 503} = Uncertain, _} = post(C, ?BOOK, F,
                #{~"title" => ~"My best draft"}, native),
            ?assert(has(Uncertain, ~"Save unconfirmed")),
            ?assert(has(Uncertain, ~"My best draft")),
            ?assertEqual(book:revision(Before), revision(Uncertain)),
            {#{stream := #{snapshot := Snapshot}}, _} = zev_test:get(C, ~"/books/1/title"),
            ?assertMatch(#{data := ~"Waiting for the saved copy…"}, Snapshot())
        end),
        ?assertEqual(Before, read())
    end).

native_and_inline_test() ->
    [journey(Mode) || Mode <- [native, ~"save"]].

journey(Mode) ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        Old = read(),
        R1 = book:revision(Old),
        Alice = #{~"title" => ~"The first draft", ~"published" => ~"2024-02-29"},
        {#{status := 403}, _} = post(C, ?BOOK, F, Alice#{~"csrf" => ~"wrong"}, Mode),
        {#{status := 422} = Missing, _} = post(C, ?BOOK, F, Alice#{~"revision" => <<>>}, Mode),
        ?assertEqual(<<>>, revision(Missing)),
        {#{status := 422} = Bad, _} = post(C, ?BOOK, F,
            Alice#{~"title" => ~"<Draft> & me", ~"published" => ~"2025-02-29"}, Mode),
        ?assert(has(Bad, ~"&lt;Draft&gt;")),
        ?assert(has(Bad, ~"2025-02-29")),
        ?assertEqual(R1, revision(Bad)),
        ?assertEqual(Old, read()),
        Winner = case Mode of native -> ~"Saved on POST"; _ -> ~"Saved in place" end,
        {Saved, C1} = post(C, ?BOOK, F, #{~"title" => Winner, ~"published" => <<>>,
            ~"id" => ~"2", ~"admin" => ~"true"}, Mode),
        #{id := 1, title := Winner, published := null} = Current = read(),
        ?assertNotEqual(R1, book:revision(Current)),
        case Mode of
            native -> ?assertMatch(#{status := 303, headers := #{~"location" := ?BOOK}}, Saved);
            _ ->
                ?assertMatch(#{status := 200, headers := #{~"zev-form" := ~"saved"}}, Saved),
                ?assertEqual(book:revision(Current), revision(Saved))
        end,
        {#{status := 409} = Stale, _} = post(C1, ?BOOK, F, Alice, Mode),
        ?assertEqual(R1, revision(Stale)),
        ?assert(has(Stale, ~"The first draft")),
        ?assertEqual(Current, read())
    end).

compare_without_writing_test() ->
    client(fun(C0) ->
        {F, C} = form(C0, ?BOOK),
        Draft = #{~"title" => ~"Autumn & winter", ~"published" => ~"2025-02-29"},
        {#{status := 303}, C1} = post(C, ?BOOK, F, #{~"title" => ~"<New title>"}, native),
        Winner = read(),
        {#{status := 200} = Review, _} = post(C1, ~"/books/1/compare", F, Draft, ~"compare"),
        ?assert(has(Review, ~"&lt;New title&gt;")),
        ?assert(has(Review, ~"Autumn &amp; winter")),
        ?assert(has(Review, ~"2025-02-29")),
        ?assert(has(Review, ~"Enter a real date")),
        ?assertNot(has(Review, ~"zev-forms.js")),
        ?assertEqual(book:revision(Winner), revision(Review)),
        ?assertEqual(Winner, read())
    end).

preferences_test() ->
    client(fun(C0) ->
        URL = ~"/preferences",
        {F, C} = form(C0, URL),
        Valid = #{~"name" => ~"Zoë & 夏", ~"days" => ~"21"},
        {#{status := 200} = Check, _} = post(C, ~"/preferences/check", F, Valid, ~"check"),
        ?assert(has(Check, ~"Zoë &amp; 夏")),
        {Unchanged, _} = zev_test:get(C, URL),
        ?assert(has(Unchanged, ~"Robin")),
        {#{status := 422} = Bad, _} = post(C, URL, F, Valid#{~"days" => ~"61"}, ~"save"),
        ?assert(has(Bad, ~"from 1 to 60")),
        {#{status := 200}, C1} = post(C, URL, F, Valid, ~"save"),
        {Updated, _} = zev_test:get(C1, URL),
        ?assert(has(Updated, ~"Zoë &amp; 夏"))
    end).

%% Navigating away during mount can end both readers before they return
%% their leases. The very next page still needs the book and author list.
edit_after_cancelled_reads_test() ->
    client(fun(C) ->
        {Pid, Ref} = spawn_monitor(fun() -> held(fun() -> exit(self(), kill) end) end),
        receive
            {'DOWN', Ref, process, Pid, killed} -> ok
        after 1000 -> error(readers_did_not_stop)
        end,
        {Page, _} = zev_test:get(C, ~"/books/1?step=1"),
        ?assertEqual(200, maps:get(status, Page)),
        ?assert(has(Page, ~"Mira Chen · Historian"))
    end).

client(Fun) ->
    zev_test:with_app(fieldnotes, #{sessions => #{origin => ?ORIGIN, store => memory}}, Fun).

read() ->
    {ok, Book} = zev_pool:run(catalogue, fun(Db) -> zev_store:get(Db, book, 1) end),
    Book.

form(C, URL) ->
    {#{status := 200} = Page, Next} = zev_test:get(C, URL),
    {zev_test:form(Page, URL), Next}.

revision(Page) ->
    #{fields := #{~"revision" := R}} = zev_test:form(Page, ?BOOK),
    R.

has(Page, Text) -> binary:match(zev_test:body(Page), Text) =/= nomatch.

post(C, _, Form, Values, native) -> zev_test:submit(C, Form, Values);
post(C, URL, #{fields := Hidden}, Values, Intent) ->
    Encoded = uri_string:compose_query(maps:to_list(maps:merge(Hidden, Values))),
    zev_test:request(C, post, URL, #{body => iolist_to_binary(Encoded),
        headers => #{~"content-type" => ~"application/x-www-form-urlencoded",
            ~"origin" => ?ORIGIN, ~"zev-form" => Intent}}).

held(Fun) ->
    zev_pool:run(catalogue, fun(_) ->
        zev_pool:run(catalogue, fun(_) ->
            {ok, #{idle := 0}} = zev_pool:status(catalogue),
            Fun()
        end)
    end).
