%% Loopback demo. The room owns one attachment. Live readers get metadata only.
-module(card_room).
-moduledoc false.
-behaviour(gen_server).
-export([start_link/0, call/1, init/1, handle_call/3, handle_info/2, handle_cast/2]).

-define(CHUNK, 262144).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
call(Message) -> gen_server:call(?MODULE, Message).
init([]) ->
    {ok, Dir} = application:get_env(cards, dir),
    {ok, Max} = application:get_env(cards, max_mib),
    %% Two staging slots and one accepted attachment, even after a room restart.
    [remove(filename:join(Dir, N)) || N <- ["1", "2", "current"]],
    {ok, #{open => true, title => ~"Survey the north trail", bytes => 0,
           dir => Dir, limit => Max * 1048576, version => 0, owners => #{}, pending => #{}}}.

handle_call({watch, Session}, {Pid, _}, #{owners := Owners} = S) ->
    monitor(process, Pid),
    Key = token(),
    {reply, Key, S#{owners := Owners#{Key => {Pid, Session}}}};
handle_call(view, _, S) ->
    {reply, maps:with([title, version, open, bytes, kind, download], S), S};
handle_call({read, Tag, Offset}, _, #{download := Tag, bytes := Size, dir := Dir} = S)
        when Offset >= 0, Offset < Size ->
    {reply, read(filename:join(Dir, "current"), Offset), S};
handle_call({read, _, _}, _, S) -> {reply, stale, S};
handle_call({rename, Title}, _, #{open := true} = S) ->
    changed(ok, S#{title := Title});
handle_call({rename, _}, _, S) -> {reply, denied, S};
handle_call({upload, Key, Session, Command}, _, #{owners := Owners, open := Open} = S) ->
    case maps:find(Key, Owners) of
        {ok, {Pid, Session}} when Open ->
            case is_process_alive(Pid) of
                true -> upload(Key, Command, S);
                false -> {reply, denied, discard(Key, S)}
            end;
        _ -> {reply, denied, S}
    end;
%% Terminal-only fault controls.
handle_call(status, _, #{owners := Owners, pending := Pending, version := V} = S) ->
    {ok, Files} = file:list_dir(maps:get(dir, S)),
    {reply, #{owners => map_size(Owners), pending => map_size(Pending),
        staged => length(Files -- ["current"]), version => V}, S};
handle_call({open, Flag}, _, S) ->
    Empty = lists:foldl(fun discard/2, S, maps:keys(maps:get(pending, S))),
    changed(ok, Empty#{open := Flag});
handle_call(kill, _, #{owners := Owners} = S) ->
    [exit(Pid, kill) || {Pid, _} <- maps:values(Owners)],
    {reply, ok, S}.

changed(Reply, S) ->
    ok = zev_events:publish(card),
    {reply, Reply, S}.

token() -> binary:encode_hex(crypto:strong_rand_bytes(16)).

upload(Key, {start, Size, Kind}, #{pending := Pending, limit := Limit, dir := Dir} = S)
        when Size > 0, Size =< Limit, map_size(Pending) < 2, not is_map_key(Key, Pending) ->
    case lists:member(Kind, [~"txt", ~"pdf", ~"png", ~"jpg"]) of
        false -> {reply, invalid, S};
        true ->
            [Slot | _] = ["1","2"] -- [N || #{slot := N} <- maps:values(Pending)],
            Id = token(),
            Timer = erlang:send_after(120000, self(), {expire, Key, Id}),
            Job = #{timer => Timer, id => Id, left => Size, offset => 0, kind => Kind,
                    tail => <<>>, slot => Slot, path => filename:join(Dir, Slot)},
            {reply, {ok, #{id => Id, chunk => ?CHUNK}}, S#{pending := Pending#{Key => Job}}}
    end;
upload(_, {start, Size, _}, #{limit := Limit} = S) when Size > 0, Size =< Limit -> {reply, busy, S};
upload(_, {start, _, _}, S) -> {reply, invalid, S};
upload(Key, {Id, Action}, #{pending := Pending} = S) ->
    case maps:find(Key, Pending) of
        {ok, #{id := Id} = Job} -> step(Key, Action, Job, S);
        _ -> {reply, invalid, S}
    end.

step(Key, {chunk, Offset, Data}, #{offset := Offset, left := Left, path := Path} = Job,
        #{pending := Pending} = S) when Left > 0, byte_size(Data) =:= min(?CHUNK, Left) ->
    case validate(Job, Data) of
        invalid -> {reply, invalid, discard(Key, S)};
        Tail ->
            Mode = case Offset of 0 -> [write, exclusive]; _ -> [append] end,
            case file:write_file(Path, Data, Mode) of
                ok ->
                    Next = Offset + byte_size(Data),
                    Updated = Job#{offset := Next, left := Left - byte_size(Data), tail := Tail},
                    {reply, {ok, #{received => Next}}, S#{pending := Pending#{Key := Updated}}};
                {error, _} -> {reply, unavailable, discard(Key, S)}
            end
    end;
step(Key, {finish, Guard}, #{left := 0, tail := <<>>, path := Path, offset := Size, kind := Kind},
        #{dir := Dir, version := Old} = S) ->
    case allowed(Guard) of
        false -> {reply, denied, discard(Key, S)};
        true ->
            case file:rename(Path, filename:join(Dir, "current")) of
                ok ->
                    Clean = discard(Key, S),
                    changed({ok, #{version => Old + 1}},
                        Clean#{bytes := Size, kind => Kind, download => token(), version := Old + 1});
                {error, _} -> {reply, unavailable, discard(Key, S)}
            end
    end;
step(Key, cancel, _, S) -> {reply, {ok, #{}}, discard(Key, S)};
step(Key, _, _, S) -> {reply, invalid, discard(Key, S)}.

%% Basic format checks for disposable data. Never interpret these files as HTML.
validate(#{kind := ~"txt", tail := Tail}, Bytes) ->
    case binary:match(Bytes, <<0>>) of
        nomatch ->
            case unicode:characters_to_binary([Tail, Bytes], utf8, utf8) of
                Bin when is_binary(Bin) -> <<>>;
                {incomplete, _, Rest} -> binary:copy(Rest);
                _ -> invalid
            end;
        _ -> invalid
    end;
validate(#{offset := N}, _) when N > 0 -> <<>>;
validate(#{kind := ~"pdf"}, <<"%PDF-", _/binary>>) -> <<>>;
validate(#{kind := ~"png"}, <<137,"PNG",13,10,26,10,_/binary>>) -> <<>>;
validate(#{kind := ~"jpg"}, <<255,216,255,_/binary>>) -> <<>>;
validate(_, _) -> invalid.

read(Path, Offset) ->
    case file:open(Path, [read, binary, raw]) of
        {ok, Fd} ->
            try file:pread(Fd, Offset, ?CHUNK) after file:close(Fd) end;
        Error -> Error
    end.

remove(Path) ->
    case file:delete(Path) of
        ok -> ok;
        {error, enoent} -> ok;
        {error, _} -> error(staging_cleanup_failed)
    end.

allowed(Guard) -> try Guard() =:= true catch _:_ -> false end.

discard(Key, #{pending := Pending} = S) ->
    case maps:take(Key, Pending) of
        {#{timer := Timer, path := Path}, Rest} ->
            remove(Path),
            erlang:cancel_timer(Timer),
            S#{pending := Rest};
        error -> S
    end.

handle_info({expire, Key, Id}, #{pending := Pending} = S) ->
    case maps:find(Key, Pending) of
        {ok, #{id := Id}} -> {noreply, discard(Key, S)};
        _ -> {noreply, S}
    end;
handle_info({'DOWN', _, process, Pid, _}, #{owners := Owners} = S) ->
    Gone = [K || {K, {P, _}} <- maps:to_list(Owners), P =:= Pid],
    {noreply, lists:foldl(fun discard/2, S#{owners := maps:without(Gone, Owners)}, Gone)};
handle_info(_, S) -> {noreply, S}.
handle_cast(_, S) -> {noreply, S}.
