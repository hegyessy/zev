%% One strict representation for form values and SQLite storage.
-module(zev_iso8601).
-moduledoc false.
-compile(warn_missing_doc).
-export([format/1, parse/2]).

-doc false.
format({Y, M, D}) -> iolist_to_binary(io_lib:format("~4..0B-~2..0B-~2..0B", [Y, M, D]));
format({Date, {H, M, S}}) ->
    iolist_to_binary([format(Date), io_lib:format("T~2..0B:~2..0B:~2..0BZ", [H, M, S])]).

-doc false.
parse(Type, Text) ->
    try
        Value = parts(Type, Text),
        case zev_model:valid(Type, Value) andalso format(Value) =:= Text of
            true -> {ok, Value};
            false -> error
        end
    catch error:badarg -> error end.

parts(date, <<Y:4/binary, "-", M:2/binary, "-", D:2/binary>>) ->
    {binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)};
parts(timestamp, <<Date:10/binary, "T", H:2/binary, ":", M:2/binary, ":", S:2/binary, "Z">>) ->
    {parts(date, Date), {binary_to_integer(H), binary_to_integer(M), binary_to_integer(S)}};
parts(_, _) -> error(badarg).
