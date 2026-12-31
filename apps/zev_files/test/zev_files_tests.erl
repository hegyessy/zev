-module(zev_files_tests).
-include_lib("eunit/include/eunit.hrl").

hidden_directory_exception_test() ->
    Root = filename:join(os:getenv("TMPDIR", "/tmp"),
        "zev-files-" ++ integer_to_list(erlang:unique_integer([positive]))),
    Security = filename:join(Root, ".well-known/security.txt"),
    ok = filelib:ensure_dir(Security),
    try
        ok = file:write_file(Security, ~"contact"),
        ok = file:write_file(filename:join(Root, ".env"), ~"private"),
        ok = file:write_file(filename:join(Root, ".well-known/.secret"), ~"private"),
        ok = file:make_symlink(Security, filename:join(Root, ".well-known/alias.txt")),
        ?assertEqual([], zev_files:scan(Root)),
        ?assertEqual([{~".well-known/security.txt", Security}],
            zev_files:scan(unicode:characters_to_binary(Root),
                #{hidden_directories => [~".well-known"]})),
        Nested = filename:join(Root, "nested/.well-known/security.txt"),
        ok = filelib:ensure_dir(Nested), ok = file:write_file(Nested, ~"nested"),
        ?assertEqual([{~".well-known/security.txt", Security}],
            zev_files:scan(Root, #{hidden_directories => [~".well-known"]}))
    after file:del_dir_r(Root)
    end.
