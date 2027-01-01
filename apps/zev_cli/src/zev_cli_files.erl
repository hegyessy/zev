%% Plans are preflighted before any writes. Generated source is user-owned.
-module(zev_cli_files).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([apply/4, read/1, project_root/1, regular_or_missing/2]).

apply(Root, Plan, Kind, DryRun) ->
    preflight(Root, Plan, Kind),
    case DryRun of
        true -> lists:foreach(fun(Op) -> report("would ", Op) end, Plan);
        false ->
            case Kind of new -> check(file:make_dir(Root), Root); existing -> ok end,
            try write_plan(Root, Plan, [])
            catch Class:Reason:Stack ->
                case Kind of new -> file:del_dir_r(Root); existing -> ok end,
                erlang:raise(Class, Reason, Stack)
            end,
            lists:foreach(fun(Op) -> report("", Op) end, Plan)
    end.

preflight(Root, Plan, Kind) ->
    case Kind of
        new -> absent(Root), directory(filename:dirname(Root));
        existing -> directory(Root)
    end,
    Paths = [element(2, Op) || Op <- Plan],
    case length(Paths) =:= length(lists:usort(Paths)) of
        true -> ok;
        false -> fail("Generator produced duplicate paths.")
    end,
    lists:foreach(fun(Op) ->
        Rel = element(2, Op),
        Parts = filename:split(Rel),
        case filename:pathtype(Rel) =:= relative andalso
            not lists:any(fun(P) -> P =:= ".." orelse P =:= "." end, Parts) of
            true -> ok;
            false -> fail("Unsafe generated path.")
        end,
        parents(Root, lists:droplast(Parts)),
        Path = filename:join(Root, Rel),
        case Op of
            {create, _, _, _} -> absent(Path);
            {replace, _, Old, _} -> regular(Path), unchanged(Path, Old);
            {delete, _, Old, _} -> regular(Path), unchanged(Path, Old)
        end
    end, Plan).

-doc false.
regular_or_missing(Root, Relative) ->
    parents(Root, lists:droplast(filename:split(Relative))),
    Path = filename:join(Root, Relative),
    case file:read_link_info(Path) of
        {error, enoent} -> false;
        {ok, #file_info{type = regular}} -> true;
        _ -> fail(["Expected a regular file or an absent path: ", Path])
    end.

parents(_, []) -> ok;
parents(Root, [Part | Rest]) ->
    Path = filename:join(Root, Part),
    case file:read_link_info(Path) of
        {error, enoent} -> ok;
        {ok, #file_info{type = directory}} -> ok;
        _ -> fail(["Refusing to write through non-directory or symlink: ", Path])
    end,
    parents(Path, Rest).

write_plan(_, [], _) -> ok;
write_plan(Root, [Op | Rest], Undo) ->
    Next = try [write_operation(filename:join(Root, element(2, Op)), Op) | Undo]
    catch Class:Reason:Stack ->
        lists:foreach(fun rollback/1, Undo),
        erlang:raise(Class, Reason, Stack)
    end,
    write_plan(Root, Rest, Next).

%% Each operation cleans up its partial file; the plan rolls back prior writes
%% once. Keeping recursion outside the try avoids repeated rollback on unwind.
write_operation(Path, {create, _, Data, Mode}) ->
    check(filelib:ensure_dir(Path), Path),
    exclusive_write(Path, Data),
    try check(file:change_mode(Path, Mode), Path)
    catch C:R:S -> file:delete(Path), erlang:raise(C, R, S) end,
    {created, Path};
write_operation(Path, {replace, _, Old, Data}) ->
    %% Each replacement is atomic; recheck edits made since planning.
    regular(Path),
    unchanged(Path, Old),
    {ok, Info} = file:read_file_info(Path),
    Temp = Path ++ ".zev-" ++ integer_to_list(erlang:unique_integer([positive])),
    exclusive_write(Temp, Data),
    try
        check(file:change_mode(Temp, Info#file_info.mode), Temp),
        check(file:rename(Temp, Path), Path)
    after file:delete(Temp) end,
    {replaced, Path, Old, iolist_to_binary(Data), Info#file_info.mode};
write_operation(Path, {delete, _, Old, _}) ->
    regular(Path),
    unchanged(Path, Old),
    {ok, Info} = file:read_file_info(Path),
    check(file:delete(Path), Path),
    {deleted, Path, Old, Info#file_info.mode}.

rollback({created, Path}) -> file:delete(Path);
rollback({deleted, Path, Old, Mode}) ->
    %% Exclusive creation preserves a file another process has recreated.
    case file:read_link_info(Path) of
        {error, enoent} ->
            exclusive_write(Path, Old),
            check(file:change_mode(Path, Mode), Path);
        _ -> ok
    end;
rollback({replaced, Path, Old, Written, Mode}) ->
    %% Preserve an external edit made after our write.
    case file:read_file(Path) of
        {ok, Written} ->
            Temp = Path ++ ".zev-rollback-" ++ integer_to_list(erlang:unique_integer([positive])),
            try
                exclusive_write(Temp, Old),
                check(file:change_mode(Temp, Mode), Temp),
                check(file:rename(Temp, Path), Path)
            after file:delete(Temp) end;
        _ -> ok
    end.

exclusive_write(Path, Data) ->
    case file:open(Path, [write, binary, exclusive]) of
        {ok, Io} ->
            try check(file:write(Io, Data), Path), check(file:sync(Io), Path)
            catch C:R:S -> file:close(Io), file:delete(Path), erlang:raise(C, R, S)
            after file:close(Io) end;
        {error, Reason} -> fail(io_lib:format("Cannot create ~s: ~p", [Path, Reason]))
    end.

unchanged(Path, Old) ->
    case read(Path) =:= Old of true -> ok; false -> fail(["File changed during generation: ", Path]) end.
absent(Path) ->
    case file:read_link_info(Path) of
        {error, enoent} -> ok;
        _ -> fail(["Already exists; nothing overwritten: ", Path])
    end.
directory(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = directory}} -> ok;
        _ -> fail(["Expected a directory, not a symlink: ", Path])
    end.
regular(Path) ->
    case file:read_link_info(Path) of
        {ok, #file_info{type = regular}} -> ok;
        _ -> fail(["Expected a regular file, not a symlink: ", Path])
    end.
read(Path) ->
    case file:read_file(Path) of
        {ok, Data} -> Data;
        {error, Reason} -> fail(io_lib:format("Cannot read ~s: ~p", [Path, Reason]))
    end.

%% The one definition of a project, for every command and both launchers: the
%% nearest folder, at or above Directory, holding a regular file named .zev.
%% Anything else by that name, such as a folder above the app, is not the
%% marker and does not end the search.
project_root(Directory) ->
    case filelib:is_regular(filename:join(Directory, ".zev")) of
        true -> Directory;
        false ->
            case filename:dirname(Directory) of
                Directory -> none;
                Parent -> project_root(Parent)
            end
    end.

check(ok, _) -> ok;
check({error, Reason}, Path) -> fail(io_lib:format("Cannot write ~s: ~p", [Path, Reason])).
report(Prefix, {Action, Path, _, _}) -> io:format("  ~s~s ~s~n", [Prefix, Action, Path]).
fail(Message) -> throw({cli_error, Message}).
