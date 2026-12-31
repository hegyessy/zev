-module(books).
-moduledoc false.
-export([routes/0, saved_copy/1, authors/1]).

routes() ->
    Team = #{
        ~"date" => date_check,
        ~"tabs" => open_tabs,
        ~"authors" => author_search,
        ~"copy" => #{
            module => saved_copy,
            inputs => #{watch => {~"date", checking}}
        }
    },
    zev_live:components(Team, [
        {get,  ~"/books/:id",         fun edit/1},
        {post, ~"/books/:id",         fun save/1},
        {post, ~"/books/:id/authors", fun find_author/1},
        {post, ~"/books/:id/compare", fun compare/1}
    ]) ++
    zev_live:components(date_check, [
        {get, ~"/books/:id/card", fun card/1}
    ]) ++
    [{post, ~"/books/:id/check", fun check/1},
     {get,  ~"/books/:id/title", fun title/1}].

edit(#{state := #{id := Id}} = Ctx) ->
    case read(Id) of
        {ok, Book} -> reply(Ctx, 200, book:form(Book), book:revision(Book), ready);
        Error -> failure(Error)
    end.

saved_copy(Id) ->
    case read(Id) of
        {ok, Book} ->
            #{values := Values} = book:form(Book),
            {ok, Values};
        Error -> Error
    end.

card(#{state := #{id := Id, base := Base}} = Ctx) ->
    case display(Id) of
        {ok, Values, _} ->
            fieldnotes:layout(Ctx, 200, #{heading => ~"Catalogue card", saved => Values,
                hint => ~"The saved copy when you opened this card.", card => Base, team => true});
        Error -> failure(Error)
    end.

%% Searching and choosing only redisplay the same draft. The original
%% revision travels with it even if somebody saves during the search.
find_author(#{state := #{form := Fields}} = Ctx) ->
    case maps:find(~"pick", Fields) of
        error -> author_search:page(Ctx, Fields);
        {ok, Pick} ->
            Draft = case Pick of
                ~"back" -> Fields;
                _ -> Fields#{~"author_id" => Pick}
            end,
            reply(Ctx, 200, book:check(Draft), revision(Fields), ready)
    end.

check(#{state := #{form := Fields}} = Ctx) ->
    Form = book:check(Fields),
    zev_http:html(book_form:render(Ctx, Form, revision(Fields), checked)).

save(#{state := #{id := Id, form := Fields}} = Ctx) ->
    #{errors := Errors} = Form = book:check(Fields),
    R = revision(Fields),
    case R of
        <<>> -> reply(Ctx, 422, Form, R, missing_revision);
        _ when map_size(Errors) > 0 -> reply(Ctx, 422, Form, R, invalid);
        _ -> commit(Ctx, Id, R, Form)
    end.

commit(Ctx, Id, R, #{submitted := Changes} = Form) ->
    Write = fun(Db) -> book:save(Db, Id, R, Changes) end,
    case zev_pool:run(catalogue, Write) of
        {ok, Saved} ->
            zev_events:publish({book, Id}),
            zev_enhance:saved(Ctx, fieldnotes:action(Ctx), fun() ->
                book_form:render(Ctx, book:form(Saved), book:revision(Saved), saved)
            end);
        {error, conflict} -> reply(Ctx, 409, Form, R, conflict);
        {error, reference} ->
            reply(Ctx, 422, Form#{errors := #{author_id => unavailable}}, R, invalid);
        {error, {validation, Issues}} -> reply(Ctx, 422, Form#{errors := Issues}, R, invalid);
        not_found -> failure(not_found);
        _ -> reply(Ctx, 503, Form, R, unconfirmed)
    end.

%% A deliberate comparison shows the exact row the next Save would replace.
%% Nothing is written here. A further change still conflicts.
compare(#{state := #{id := Id, form := Fields} = State} = Ctx) ->
    case display(Id) of
        {ok, Values, R} ->
            Review = Ctx#{state := State#{saved => Values}},
            reply(Review, 200, book:check(Fields), R, review);
        not_found -> failure(not_found);
        _ -> reply(Ctx, 503, book:check(Fields), revision(Fields), unavailable)
    end.

revision(Fields) -> maps:get(~"revision", Fields, <<>>).

reply(#{state := State} = Ctx, Status, Form, R, Notice) ->
    Selected = book:author_id(Form),
    Options = lookup(fun(Db) -> author:options(Db, Selected) end),
    Authors = case Options of {ok, Rows} -> Rows; _ -> [] end,
    Page = Ctx#{state := State#{authors => Authors}},
    fieldnotes:page(Page, Status, book_form:render(Page, Form, R, Notice)).

failure(not_found) -> zev_http:text(404, ~"Book not found.");
failure(_) -> zev_http:text(503, ~"The catalogue is temporarily unavailable.").

read(Id) -> lookup(fun(Db) -> zev_store:get(Db, book, Id) end).

authors(Query) ->
    lookup(fun(Db) -> author:search(Db, Query) end).

%% Cards and comparisons show the author's catalogue label. A date
%% watcher needs only the fields on the book itself.
display(Id) ->
    lookup(fun(Db) ->
        maybe
            {ok, Book} ?= zev_store:get(Db, book, Id),
            {ok, #{author := Author}} ?= zev_store:load(Db, Book, [author]),
            #{values := Values} = book:form(Book),
            {ok, Values#{author => author:label(Author)}, book:revision(Book)}
        end
    end).

%% A redirected GET can compete with several readers. Never replay a read.
lookup(Read) -> zev_pool:run(catalogue, #{wait => 31}, Read).

title(#{state := #{id := Id}}) ->
    zev_sse:response([{book, Id}], fun() -> title_snapshot(Id) end).

title_snapshot(Id) ->
    case read(Id) of
        {ok, #{title := Title} = Book} ->
            #{id => book:revision(Book), event => ~"message", data => Title};
        not_found -> close;
        _ -> #{id => <<>>, event => ~"message", data => ~"Waiting for the saved copy…"}
    end.
