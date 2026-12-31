-module(@@PAGE@@).
-behaviour(zev_page).
-export([routes/0, index/1, new/1, show/1, edit/1, create/1, update/1@@DELETE_EXPORT@@, render/1]).

routes() ->
    [@@ROUTES@@].

index(#{store := Store} = Ctx) ->
    maybe
        {ok, Params} ?= zev_http:query(Ctx),
        {ok, After} ?= number(maps:get(~"after", Params, ~"0")),
        {ok, Filter, Text} ?= filter(maps:remove(~"after", Params)),
        Query = Filter#{where => [{id, gt, After}], limit => 100},
        {ok, #{rows := Rows, next := Next}} ?= zev_store:page(Store, @@MODEL@@, Query),
        Members = [#{label => label(Row), url => @@PATHS@@:show(Id)}
                   || #{id := Id} = Row <:- Rows],
        {render, #{view => ~"index", members => Members, query => Text,
            collection_url => @@PATHS@@:index(), new_url => @@PATHS@@:new(),
            next => next(Next, Rows, Params)}}
    else
        invalid -> zev_http:text(400, ~"Invalid page or search");
        {error, Status} when is_integer(Status) -> zev_http:text(Status, ~"Invalid query");
        {error, _} -> unavailable()
    end.

@@SEARCH_QUERY@@
@@SEARCH_FIELDS@@

next(done, _, _) -> false;
next(_, Rows, Params) ->
    #{id := Last} = lists:last(Rows),
    Query = uri_string:compose_query(maps:to_list(Params#{~"after" => integer_to_binary(Last)})),
    <<$?, Query/binary>>.

@@DISPLAY_VALUE@@

new(_) -> form(~"new", new, bind(@@MODEL@@, #{}), <<>>, 200).
show(Ctx) -> detail(Ctx, ~"show").
edit(Ctx) -> detail(Ctx, ~"edit").

detail(Ctx, View) ->
    with_row(Ctx, fun(#{id := Id, '__meta__' := #{revision := Rev}} = Row) ->
        form(View, Id, bind(Row, #{}), Rev, 200)
    end).

with_row(#{store := Store} = Ctx, Fun) ->
    maybe
        {ok, Id} ?= number(zev_http:param(~"id", Ctx)),
        true ?= Id > 0,
        {ok, Row} ?= zev_store:get(Store, @@MODEL@@, Id),
        Fun(Row)
    else
        {error, _} -> unavailable();
        _ -> zev_http:text(404, ~"Record not found")
    end.

number(Text) when byte_size(Text) =< 19 ->
    try binary_to_integer(Text) of
        N when N >= 0, N < 1 bsl 63 ->
            case integer_to_binary(N) of Text -> {ok, N}; _ -> invalid end;
        _ -> invalid
    catch error:badarg -> invalid end;
number(_) -> invalid.

bind(Source, Fields) ->
    zev_model_form:bind(Source, [@@FIELDS@@], Fields).

create(#{store := Store, state := #{form := Fields}}) ->
    save(Store, new, bind(@@MODEL@@, Fields), <<>>).

update(#{store := Store, state := #{form := Fields}} = Ctx) ->
    Revision = maps:get(~"revision", Fields, <<>>),
    with_row(Ctx, fun(#{id := Id, '__meta__' := #{revision := Current}} = Row) ->
        Form = bind(Row, Fields),
        %% Never give a stale draft the revision we just read.
        case Revision of
            <<>> -> form(~"edit", Id, Form, <<>>, 422);
            Current -> save(Store, Id, Form, Revision);
            _ -> form(~"edit", Id, Form, Revision, 409)
        end
    end).

save(Store, Target, Form, Revision) ->
    case zev_store:save(Store, Form) of
        {ok, #{id := Id}} -> zev_http:redirect(@@PATHS@@:show(Id));
        {error, {validation, Errors}} ->
            View = case Target of new -> ~"new"; _ -> ~"edit" end,
            form(View, Target, Form#{errors := Errors}, Revision, 422);
        {error, conflict} -> form(~"edit", Target, Form, Revision, 409);
        {error, _} -> unavailable()
    end.

@@DELETE_HELPER@@
form(View, Target, #{values := Values, errors := Errors}, Revision, Status) ->
    Links = case Target of
        new -> #{action => @@PATHS@@:index()};
        Id -> #{action => @@PATHS@@:show(Id), edit_url => @@PATHS@@:edit(Id),
            delete_url => @@PATHS@@:delete(Id)}
    end,
    Message = case Status of
        200 -> <<>>;
        409 -> ~"This record changed. Open the latest record before trying again.";
        422 -> ~"Check the fields and use the original form."
    end,
    Issues = case Status of 422 -> Errors; _ -> #{} end,
    {render, Links#{view => View, values => Values, field_errors => Issues,@@SELECTIONS@@
        collection_url => @@PATHS@@:index(), revision => Revision, message => Message},
        #{status => Status}}.

@@CHOICE@@
unavailable() -> zev_http:text(503, ~"Storage unavailable. Check the latest record before retrying a write.").

render(#{data := #{view := View}} = Ctx) ->
    zev_view:template(Ctx, <<"@@NAME@@/", View/binary>>).
