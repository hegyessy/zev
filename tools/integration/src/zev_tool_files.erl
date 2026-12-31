-module(zev_tool_files).
-include_lib("kernel/include/file.hrl").
-export([temporary/1, copy/2, copy/3, read/1, write/2, replace/3]).

temporary(Fun) ->
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Base, "zev tooling " ++ os:getpid() ++ " " ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    try Fun(Root) after ok = file:del_dir_r(Root) end.

copy(Source, Target) ->
    copy(Source, Target, fun(Name) ->
        lists:member(Name, ["_build", ".rebar3", "__pycache__", "data"])
    end).

copy(Source, Target, Ignore) ->
    {ok, Info} = file:read_link_info(Source),
    case Info#file_info.type of
        symlink ->
            {ok, Link} = file:read_link(Source),
            ok = filelib:ensure_dir(Target),
            file:make_symlink(Link, Target);
        directory ->
            ok = filelib:ensure_dir(filename:join(Target, "placeholder")),
            {ok, Names} = file:list_dir(Source),
            [copy(filename:join(Source, Name), filename:join(Target, Name), Ignore) || Name <- Names,
                not Ignore(Name)], ok;
        regular ->
            ok = filelib:ensure_dir(Target),
            {ok, _} = file:copy(Source, Target),
            ok = file:write_file_info(Target, #file_info{mode = Info#file_info.mode,
                atime = Info#file_info.atime, mtime = Info#file_info.mtime})
    end.

read(Path) -> {ok, Bytes} = file:read_file(Path), Bytes.
write(Path, Bytes) -> ok = filelib:ensure_dir(Path), file:write_file(Path, Bytes).

%% Edit at an anchor that must occur exactly once, so template drift fails.
replace(Path, Anchor, Replacement) ->
    [Before, After] = binary:split(read(Path), Anchor, [global]),
    write(Path, [Before, Replacement, After]).
