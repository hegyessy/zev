-module(ledger_form).
-export([transfer/1, transfer_data/1, goal/1]).

transfer_fields() ->
    [{~"direction", direction, text}, {~"category_id", category_id, integer},
     {~"amount", cents, text}].

transfer(Params) ->
    Form = zev_form:cast(transfer_fields(), Params),
    Directed = convert(Form, direction, fun direction/1),
    Identified = convert(Directed, category_id, fun category_id/1),
    convert(Identified, cents, fun positive_cents/1).

transfer_data(Form) ->
    zev_form:data(transfer_fields(), Form).

direction(~"to_category") -> {ok, ~"to_category"};
direction(~"to_main") -> {ok, ~"to_main"};
direction(_) -> {error, invalid_direction}.

category_id(Id) ->
    case Id > 0 andalso zev_model:valid(integer, Id) of
        true -> {ok, Id};
        false -> {error, invalid_category}
    end.

%% A partial edit distinguishes an omitted value from an explicit clear.
%% Supplying a date requires a positive goal in the same submission.
goal(Params) ->
    Fields = [{~"amount", cents, {nullable, text}}, {~"goal_date", goal_date, {nullable, text}}],
    Form = zev_form:cast(Fields, Params, #{partial => true}),
    Amount = convert(Form, cents, fun positive_cents/1),
    case convert(Amount, goal_date, fun date_value/1) of
        #{attributes := #{goal_date := Date} = Attrs, errors := []} = Goal when Date =/= null ->
            case maps:get(cents, Attrs, null) of
                null -> Goal#{errors := [#{path => [cents], code => missing_goal}]};
                _ -> Goal
            end;
        Goal -> Goal
    end.

%% Cast already handled non-scalars. Keep the original values for redisplay.
convert(#{attributes := Attrs, errors := Errors} = Form, Key, Parse) ->
    case maps:get(Key, Attrs, null) of
        null -> Form;
        Value ->
            case Parse(Value) of
                {ok, Typed} -> Form#{attributes := Attrs#{Key := Typed}};
                {error, Code} ->
                    Form#{attributes := maps:remove(Key, Attrs),
                          errors := Errors ++ [#{path => [Key], code => Code}]}
            end
    end.

%% Up to nine whole digits and two decimal places. Never round the input.
positive_cents(Text) ->
    case re:run(Text, ~S"\A[0-9]{1,9}(?:\.[0-9]{1,2})?\z", [{capture, none}]) of
        match ->
            [Whole | Tail] = binary:split(Text, ~"."),
            Minor = case Tail of
                [] -> ~"00";
                [<<Digit>>] -> <<Digit, $0>>;
                [Pair] -> Pair
            end,
            case binary_to_integer(<<Whole/binary, Minor/binary>>) of
                0 -> {error, invalid_amount};
                N -> {ok, N}
            end;
        nomatch -> {error, invalid_amount}
    end.

date_value(Text) ->
    case re:run(Text, ~S"\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z", [{capture, all_but_first, binary}]) of
        {match, [Y, M, D]} ->
            Date = {binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)},
            case zev_model:valid(date, Date) of
                true -> {ok, Date};
                false -> {error, invalid_date}
            end;
        nomatch -> {error, invalid_date}
    end.
