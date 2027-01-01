-module(zev_env_tests).
-include_lib("eunit/include/eunit.hrl").

with_env(Value, Test) ->
    Name = "ZEV_ENV_TEST_VALUE",
    Before = os:getenv(Name),
    set(Name, Value),
    try Test(Name) after set(Name, Before) end.
set(Name, false) -> os:unsetenv(Name);
set(Name, Value) -> os:putenv(Name, Value).

required_and_defaults_test() -> with_env(false, fun(Name) ->
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, required}, zev_env:required(Name)),
    ?assertEqual(<<"default">>, zev_env:get(Name, <<"default">>)),
    ?assertEqual(4000, zev_env:integer(Name, 4000)),
    ?assertEqual(false, zev_env:boolean(Name, false)),
    ?assertEqual(<<"local">>, zev_env:required(Name, #{list_to_binary(Name) => <<"local">>})),
    ?assertError(invalid_environment_name, zev_env:required("bad=name"))
end).

invalid_arguments_do_not_echo_values_test() -> with_env(false, fun(Name) ->
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, expected_fallback_map},
        zev_env:required(Name, <<"private">>)),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, expected_binary_default},
        zev_env:get(Name, #{private => <<"data">>})),
    ?assertError({invalid_env_file, unreadable}, zev_env:from_file(<<0, "private">>)),
    ?assertError({invalid_env_file, unreadable}, zev_env:from_file(os:getenv("TMPDIR", "/tmp")))
end).

typed_values_and_precedence_test() -> with_env("4100", fun(Name) ->
    Local = #{list_to_binary(Name) => <<"9000">>},
    ?assertEqual(4100, zev_env:integer(Name, 4000, Local)),
    ?assertEqual(<<"4100">>, zev_env:get(Name, <<>>, Local)),
    os:putenv(Name, "true"), ?assertEqual(true, zev_env:boolean(Name, false)),
    os:putenv(Name, "false"), ?assertEqual(false, zev_env:boolean(Name, true)),
    os:putenv(Name, ""),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, empty}, zev_env:required(Name, Local)),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, expected_integer}, zev_env:integer(Name, 80)),
    os:putenv(Name, "yes"),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, expected_true_or_false}, zev_env:boolean(Name, false))
end).

secret_display_and_errors_test() -> with_env("secret-sentinel-9281", fun(Name) ->
    Secret = zev_env:secret(Name),
    ?assertEqual(<<"secret-sentinel-9281">>, zev_env:reveal(Secret)),
    Printed = iolist_to_binary(io_lib:format("~tp", [#{api_key => Secret}])),
    ?assertEqual(nomatch, binary:match(Printed, <<"secret-sentinel-9281">>)),
    try zev_env:integer(Name, 123) of _ -> error(expected_failure)
    catch error:Reason:Stack ->
        ?assertEqual({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, expected_integer}, Reason),
        ?assertEqual(nomatch, binary:match(iolist_to_binary(io_lib:format("~tp", [{Reason, Stack}])),
            <<"secret-sentinel-9281">>))
    end
end).

%% A plain key, or a value revealed twice, is the accident the wrapper covers:
%% the whole exception, stack frames included, must not repeat the argument.
reveal_of_a_plain_value_does_not_echo_it_test() ->
    Marker = ~"secret-sentinel-4417",
    [begin
        {Class, Reason, Stack} = try zev_env:reveal(Value) of _ -> error(expected_failure)
            catch C:R:S -> {C, R, S} end,
        ?assertEqual({error, invalid_secret}, {Class, Reason}),
        Printed = iolist_to_binary(io_lib:format("~0tp", [{Class, Reason, Stack}])),
        ?assertEqual(nomatch, binary:match(Printed, Marker))
    end || Value <- [Marker, binary_to_list(Marker), {zev_secret, Marker},
                     {zev_secret, fun(_) -> Marker end}, #{key => Marker}]],
    ok.

file_sources_test() -> with_env(false, fun(Name) -> with_file(fun(Path) ->
    ok = file:write_file(Path, <<"# Local only\r\nZEV_ENV_TEST_VALUE='hello # world'\r\nEMPTY=\nLITERAL=\"${HOME}\\n\"\n">>),
    Local = zev_env:from_file(Path),
    ?assertEqual(<<"hello # world">>, zev_env:required(Name, Local)),
    ?assertEqual(<<"${HOME}\\n">>, maps:get(<<"LITERAL">>, Local)),
    ?assertEqual(false, os:getenv(Name)),
    os:putenv(Name, "host"), ?assertEqual(<<"host">>, zev_env:required(Name, Local)),
    ok = file:write_file(Path, <<"KEY=secret-sentinel-9281\nKEY=duplicate\n">>),
    ?assertError({invalid_env_file, {line, 2}}, zev_env:from_file(Path)),
    ok = file:write_file(Path, <<"KEY='unterminated\n">>),
    ?assertError({invalid_env_file, {line, 1}}, zev_env:from_file(Path)),
    ok = file:write_file(Path, <<255>>),
    ?assertError({invalid_env_file, expected_utf8}, zev_env:from_file(Path))
end) end).

%% Some Windows editors save UTF-8 with a leading byte-order mark.
leading_byte_order_mark_is_ignored_test() -> with_file(fun(Path) ->
    Mark = <<16#EF, 16#BB, 16#BF>>,
    ok = file:write_file(Path, <<Mark/binary, "FIRST=one\r\nSECOND='two'\r\n">>),
    ?assertEqual(#{~"FIRST" => ~"one", ~"SECOND" => ~"two"}, zev_env:from_file(Path)),
    ok = file:write_file(Path, <<Mark/binary, "# Local only\nFIRST=one\n">>),
    ?assertEqual(#{~"FIRST" => ~"one"}, zev_env:from_file(Path)),
    ok = file:write_file(Path, Mark),
    ?assertEqual(#{}, zev_env:from_file(Path)),
    %% Line numbers still count from the first line, and a mark anywhere else
    %% is part of a name, which makes that line malformed.
    ok = file:write_file(Path, <<Mark/binary, "FIRST=one\nnot a pair\n">>),
    ?assertError({invalid_env_file, {line, 2}}, zev_env:from_file(Path)),
    ok = file:write_file(Path, <<"FIRST=one\n", Mark/binary, "SECOND=two\n">>),
    ?assertError({invalid_env_file, {line, 2}}, zev_env:from_file(Path)),
    ok = file:write_file(Path, <<Mark/binary, Mark/binary, "FIRST=one\n">>),
    ?assertError({invalid_env_file, {line, 1}}, zev_env:from_file(Path))
end).

secret_files_and_limits_test() -> with_env(false, fun(Name) -> with_file(fun(Path) ->
    os:putenv(Name, Path),
    %% Secret files preserve exact bytes, including newlines and non-text keys.
    ok = file:write_file(Path, <<0, 255, "private\n">>),
    ?assertEqual(<<0, 255, "private\n">>, zev_env:reveal(zev_env:secret_file(Name))),
    ok = file:write_file(Path, <<>>),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, empty_secret_file}, zev_env:secret_file(Name)),
    ok = file:write_file(Path, binary:copy(<<"x">>, 65537)),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, {secret_file, too_large}}, zev_env:secret_file(Name)),
    ?assertError({invalid_env_file, too_large}, zev_env:from_file(Path)),
    os:putenv(Name, lists:duplicate(65537, $x)),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, invalid_or_too_large}, zev_env:secret(Name)),
    os:putenv(Name, Path ++ ".missing"),
    ?assertError({invalid_environment, <<"ZEV_ENV_TEST_VALUE">>, {secret_file, unreadable}}, zev_env:secret_file(Name))
end) end).

with_file(Test) ->
    Path = filename:join(os:getenv("TMPDIR", "/tmp"), "zev-env-test-" ++ integer_to_list(erlang:unique_integer([positive]))),
    try Test(Path) after file:delete(Path) end.

host_text_and_fallback_bytes_test() -> with_env(false, fun(Name) ->
    Key = list_to_binary(Name),
    Fallback = #{Key => <<"caf", 233>>},
    ?assertError({invalid_environment, Key, expected_utf8}, zev_env:secret(Key, Fallback)),
    true = os:putenv(Name, "café"),
    ?assertEqual(~"café", zev_env:reveal(zev_env:secret(Key, Fallback)))
end).

invalid_fallback_stack_test() -> with_env(false, fun(Name) ->
    Marker = ~"invalid-secret-sentinel",
    try zev_env:integer(Name, 0, #{list_to_binary(Name) => Marker}) of
        _ -> ?assert(false)
    catch error:{invalid_environment, _, expected_integer}:Stack ->
        ?assertMatch([{zev_env, fail, 2, _} | _], Stack),
        ?assertEqual(nomatch, binary:match(term_to_binary(Stack), Marker))
    end
end).
