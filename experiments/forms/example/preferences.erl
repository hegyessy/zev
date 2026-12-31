-module(preferences).
-moduledoc false.
-export([routes/0]).

routes() ->
    [{get,  ~"/preferences",       fun edit/1},
     {post, ~"/preferences/check", fun check/1},
     {post, ~"/preferences",       fun save/1}].

-spec fields() -> [zev_form:field()].
fields() -> [{~"name", display_name, text}, {~"days", days, integer}].

edit(Ctx) ->
    Settings = zev_session:get(settings, Ctx, #{display_name => ~"Robin", days => 14}),
    fieldnotes:page(Ctx, 200, render(Ctx, zev_form:values(fields(), Settings), <<>>)).

check(#{state := #{form := Fields}} = Ctx) ->
    Form = validate(Fields),
    Notice = case Form of
        #{errors := [], attributes := #{display_name := Name, days := Days}} ->
            Unit = case Days of 1 -> ~"day"; _ -> ~"days" end,
            <<Name/binary, " · "/utf8, (integer_to_binary(Days))/binary, " ", Unit/binary>>;
        _ -> ~"Check the fields above."
    end,
    zev_http:html(render(Ctx, Form, Notice)).

save(#{state := #{form := Fields}} = Ctx) ->
    case validate(Fields) of
        #{errors := [], attributes := Settings} = Form ->
            Response = zev_enhance:saved(Ctx, ~"/preferences", fun() ->
                render(Ctx, Form, ~"Saved for this browser.")
            end),
            zev_session:put(settings, Settings, Response);
        Invalid ->
            fieldnotes:page(Ctx, 422, render(Ctx, Invalid, ~"Check the fields above."))
    end.

-spec validate(#{binary() => binary()}) -> zev_form:form().
validate(Fields) ->
    #{attributes := Typed, errors := Issues} = Form = zev_form:cast(fields(), Fields),
    Invalid = [#{path => [Key], code => invalid} ||
        Key := Value <- Typed, not valid(Key, Value)],
    Form#{errors := Issues ++ Invalid}.

valid(display_name, Name) ->
    string:trim(Name) =/= <<>> andalso string:length(Name) =< 60;
valid(days, Days) -> Days >= 1 andalso Days =< 60.

render(Ctx, Form, Notice) ->
    Data = (zev_form:data(fields(), Form))#{notice => Notice},
    zev_view:content(zev_view:fragment(Ctx, ~"preferences", Data, #{})).
