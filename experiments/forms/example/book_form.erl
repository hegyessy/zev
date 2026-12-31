-module(book_form).
-moduledoc false.
-include_lib("zev_html/include/zev_html.hrl").
-export([render/4]).

-type status() :: ready | review | checked | invalid | saved | conflict |
                  missing_revision | unavailable | unconfirmed.

-spec render(zev_http:context(), zev_model:change(), binary(), status()) -> iodata().
render(#{state := #{csrf := Csrf, base := Base, step := Step}} = Ctx,
       #{errors := Errors} = Draft, Revision, State) ->
    Attrs = #{id => ~"book", method => ~"post", action => fieldnotes:action(Ctx)},
    Events = case State of review -> #{}; _ -> events(Step, Base) end,
    Inline = maps:is_key('data-zev-submit', Events),
    Form = ?Form(maps:merge(Attrs, Events), [
        ?Input(#{type => ~"hidden", name => ~"csrf", value => Csrf}),
        ?Input(zev_html:attrs([{type, ~"hidden"}, {name, ~"revision"}, {value, Revision},
                               {'data-zev-revision', ~"", Inline}])),
        field(title, ~"Book title", Draft),
        author(Ctx, Draft),
        field(published, ~"Publication date", Draft),
        ?Div(#{class => ~"actions"}, actions(State, Ctx)),
        zev_html:element(output, notice(State), message(State, Errors))
    ]),
    zev_html:render(Form).

%% These clauses let the walkthrough serve each stage side by side.
events(1, _) -> #{};
events(2, Base) -> #{'data-zev-check' => <<Base/binary, "/check">>};
events(_, Base) -> (events(2, Base))#{'data-zev-submit' => ~"inline"}.

actions(review, Ctx) ->
    [
        ?Button(#{type => ~"submit"}, ~"Save my version"),
        ?A(#{href => fieldnotes:action(Ctx)}, ~"Discard my draft")
    ];
actions(_, Ctx) ->
    Submit = #{type => ~"submit"},
    Compare = fieldnotes:action(Ctx, ~"/compare"),
    Find = fieldnotes:action(Ctx, ~"/authors"),
    [
        ?Button(Submit, ~"Save book"),
        ?Button(Submit#{class => ~"link", formaction => Compare}, ~"Compare with saved copy"),
        ?Button(Submit#{class => ~"link find", formaction => Find}, ~"Find another author")
    ].

%% Feedback only needs the output. The ordinary page supplies the options.
author(#{state := State}, #{errors := Errors} = Draft) ->
    ?Div(#{class => ~"field"}, [
        author_controls(State, Draft),
        zev_html:element(output, #{id => ~"author-error", for => ~"author"},
            issue(author_id, maps:get(author_id, Errors, none)))
    ]).

author_controls(#{authors := _} = State, Draft) ->
    [
        ?Label(#{for => ~"author"}, ~"Author"),
        ?A(#{class => ~"jump", href => ~"#author-query"}, ~"Find an author"),
        author_select(author_options(State), Draft)
    ];
author_controls(_, _) -> [].

%% On Compare, the librarian can keep the saved author alongside their own
%% edits even when neither author is among the initial suggestions.
author_options(#{authors := Authors} = State) ->
    Options = [{integer_to_binary(Id), author:label(A)} || #{id := Id} = A <:- Authors],
    case State of
        #{saved := #{author_id := Id, author := Label}} when Id =/= <<>> ->
            lists:keystore(Id, 1, Options, {Id, Label});
        _ -> Options
    end.

author_select(Options, #{values := #{author_id := Raw}} = Draft) ->
    Selected = case book:author_id(Draft) of
        Id when is_integer(Id) -> integer_to_binary(Id);
        _ -> Raw
    end,
    %% Keep an invalid choice on redisplay. Falling back to blank would clear the relationship.
    Unavailable = Selected =/= <<>> andalso not lists:keymember(Selected, 1, Options),
    ?Select(#{id => ~"author", name => ~"author_id", 'aria-describedby' => ~"author-error"}, [
        ?Option(#{value => <<>>}, ~"No author"),
        [?Option(#{value => Raw, selected => true}, ~"Unavailable author") || Unavailable],
        [?Option(#{value => Value, selected => Value =:= Selected}, Label)
            || {Value, Label} <:- Options]
    ]).

field(Key, Label, #{values := Values, errors := Errors}) ->
    Name = atom_to_binary(Key),
    Issue = <<Name/binary, "-error">>,
    ?Div(#{class => ~"field"}, [
        ?Label(#{for => Name}, Label),
        ?Input(#{id => Name, name => Name, value => maps:get(Key, Values),
                 'aria-describedby' => Issue, autocomplete => ~"off",
                 placeholder => hint(Key)}),
        zev_html:element(output, #{id => Issue, for => Name},
                         issue(Key, maps:get(Key, Errors, none)))
    ]).

hint(title) -> ~"Title";
hint(published) -> ~"YYYY-MM-DD · optional".

issue(_, none) -> <<>>;
issue(_, too_long) -> ~"Use at most 120 characters.";
issue(author_id, unavailable) -> ~"This author is no longer available. Choose another author.";
issue(author_id, _) -> ~"Choose an author from the catalogue.";
issue(title, _) -> ~"Enter a title.";
issue(published, _) -> ~"Enter a real date such as 2024-02-29, or leave it blank.".

notice(State) when State =:= conflict; State =:= missing_revision; State =:= unconfirmed ->
    #{id => ~"notice", role => ~"alert"};
notice(_) -> #{id => ~"notice"}.

message(ready, _) -> <<>>;
message(review, Errors) when map_size(Errors) =:= 0 -> <<>>;
message(saved, _) -> ~"Saved.";
message(checked, Errors) when map_size(Errors) =:= 0 -> ~"The fields look valid.";
message(conflict, _) -> ~"This book changed. Compare the two versions before saving.";
message(missing_revision, _) -> ~"Compare with the saved copy to start a fresh edit.";
message(unconfirmed, _) -> ~"Save unconfirmed. Compare with the saved copy before trying again.";
message(unavailable, _) -> ~"Could not load the saved copy. Try comparing again in a moment.";
message(_, _) -> ~"Check the fields above.".
