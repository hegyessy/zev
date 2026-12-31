-module(zev_types_tests).
-include_lib("eunit/include/eunit.hrl").
-export([schema/0]).

library_types_test() ->
    Source = zev_types:module(library_types, library:models()),
    ?assertEqual(Source, zev_types:module(library_types, lists:reverse(library:models()))),
    compile_source(library_types, Source),
    [?assertNotEqual(nomatch, binary:match(Source, Text)) || Text <- [
        ~"model := library_loan, revision := binary()",
        ~"book_id := pos_integer()",
        ~"issued_at := calendar:datetime() | null",
        ~"returned := calendar:date() | null",
        ~"book => library_book() | null",
        ~"loans => [library_loan()]"
    ]].

schema() ->
    #{table => counters, fields => #{'end' => integer}}.

quoted_names_test() ->
    Source = zev_types:module('case', [?MODULE]),
    compile_source('case', Source).

compile_source(Name, Source) ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
        "types-" ++ binary_to_list(binary:encode_hex(crypto:strong_rand_bytes(12)))),
    File = filename:join(Dir, atom_to_list(Name) ++ ".erl"),
    ok = file:make_dir(Dir),
    try
        ok = file:write_file(File, Source),
        ?assertMatch({ok, Name, _, []}, compile:file(File, [binary, return, warnings_as_errors]))
    after
        file:delete(File),
        file:del_dir(Dir)
    end.
