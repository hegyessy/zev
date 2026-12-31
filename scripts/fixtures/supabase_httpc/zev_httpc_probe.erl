-module(zev_httpc_probe).
-moduledoc false.
-export([main/0]).

-doc false.
main() ->
    [Mode, Output] = init:get_plain_arguments(),
    spawn(fun() -> receive stop -> ok after 180000 -> halt(124) end end),
    Started = erlang:monotonic_time(millisecond),
    Base = #{mode => list_to_binary(Mode), otp => otp_version(),
        erts => list_to_binary(erlang:system_info(version)),
        architecture => list_to_binary(erlang:system_info(system_architecture)),
        os => unicode:characters_to_binary(io_lib:format("~p", [os:type()])),
        schedulers => erlang:system_info(schedulers_online)},
    {ok, _} = application:ensure_all_started(ssl),
    ok = application:load(inets),
    {ok, Inets} = application:get_key(inets, vsn),
    Report = try
        case Mode of
            "capabilities" ->
                Observations = capabilities(),
                Complete = lists:all(fun(#{outcome := Outcome}) ->
                    lists:member(Outcome, [~"accepted", ~"rejected"])
                end, Observations),
                Base#{passed => Complete, observations => Observations};
            _ ->
                TestMode = case Mode of "baseline" -> baseline; "prototype" -> prototype end,
                ok = application:set_env(zev_httpc_probe, mode, TestMode),
                Result = eunit:test(zev_httpc_probe_tests, [verbose]),
                Matrix = api_matrix(),
                Base#{passed => Result =:= ok andalso lists:all(fun(#{passed := P}) -> P end, Matrix),
                    oversized_body_cases => Matrix, malformed_framing => malformed_framing()}
        end
    catch Class:Reason ->
        Base#{passed => false, error => safe_term({Class, Reason})}
    end,
    Final = Report#{inets => list_to_binary(Inets),
        elapsed_ms => erlang:monotonic_time(millisecond) - Started},
    ok = file:write_file(Output, [json:encode(Final), $\n]),
    case maps:get(passed, Final) of true -> halt(0); false -> halt(1) end.

otp_version() ->
    Path = filename:join([code:root_dir(), "releases", erlang:system_info(otp_release), "OTP_VERSION"]),
    case file:read_file(Path) of
        {ok, Bytes} -> string:trim(Bytes);
        _ -> list_to_binary(erlang:system_info(otp_release))
    end.

capabilities() ->
    {ok, _} = application:ensure_all_started(inets),
    {ok, _} = inets:start(httpc, [{profile, zev_httpc_native_probe}]),
    ok = httpc:set_options([{cookies, disabled}], zev_httpc_native_probe),
    try
        Bodies = [native(Status, Framing, Stream) || Status <- [200, 201, 401, 503],
            Framing <- [fixed, chunked, close], Stream <- [false, true]],
        Headers = [header_limit(Status) || Status <- [200, 503]],
        Bodies ++ Headers
    after inets:stop(httpc, zev_httpc_native_probe) end.

api_matrix() ->
    [begin
        Body = binary:copy(~"x", 16384),
        Result = zev_httpc_probe_tls:with_server(fun(_) -> response(Status, Framing, Body) end,
            #{max_body => 1024}, fun(Client) ->
                zev_supabase:request(Client, get, ~"/rest/v1/probe", [], anonymous, undefined)
            end),
        #{status => Status, framing => atom_to_binary(Framing),
          result => safe_term(Result), passed => Result =:= {error, response_too_large}}
    end || Status <- [200, 201, 401, 503], Framing <- [fixed, chunked, close]].

malformed_framing() ->
    Cases = [
        {~"truncated_fixed_body", ~"HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\n{}"},
        {~"invalid_chunk_size", ~"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\nZZ\r\n{}\r\n0\r\n\r\n"},
        {~"conflicting_framing", ~"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\n{}\r\n0\r\n\r\n"}],
    [begin
        Result = zev_httpc_probe_tls:with_server(fun(_) -> Response end,
            #{timeout => 500}, fun(Client) ->
                zev_supabase:request(Client, get, ~"/rest/v1/probe", [], anonymous, undefined)
            end),
        #{scenario => Name, result => safe_term(Result)}
    end || {Name, Response} <- Cases].

native(Status, Framing, Stream) ->
    Body = binary:copy(~"x", 16384),
    Response = response(Status, Framing, Body),
    Result = zev_httpc_probe_tls:with_server(fun(_) -> Response end,
        fun(Client) -> native_request(Client, Stream) end),
    Result#{status_sent => Status, framing => atom_to_binary(Framing),
        requested_streaming => Stream, sent_body_bytes => byte_size(Body), max_body_size => 1024}.

header_limit(Status) ->
    Response = [~"HTTP/1.1 ", integer_to_binary(Status), ~" Response\r\nX-Padding: ",
        binary:copy(~"x", 2048), ~"\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]"],
    Result = zev_httpc_probe_tls:with_server(fun(_) -> Response end,
        fun(Client) -> native_request(Client, false) end),
    Result#{status_sent => Status, framing => ~"fixed", test => ~"header_limit",
        sent_header_padding_bytes => 2048, max_header_size => 1024}.

response(Status, Framing, Body) ->
    Head = [~"HTTP/1.1 ", integer_to_binary(Status), ~" Response\r\nConnection: close\r\n"],
    case Framing of
        fixed -> [Head, ~"Content-Length: ", integer_to_binary(byte_size(Body)), ~"\r\n\r\n", Body];
        chunked -> [Head, ~"Transfer-Encoding: chunked\r\n\r\n4000\r\n", Body, ~"\r\n0\r\n\r\n"];
        close -> [Head, ~"\r\n", Body]
    end.

native_request(Client, Stream) ->
    URL = binary_to_list(iolist_to_binary([~"https://localhost:",
        integer_to_binary(maps:get(port, Client)), ~"/rest/v1/probe"])),
    SSL = [{verify, verify_peer}, {server_name_indication, "localhost"},
        {customize_hostname_check, [{match_fun, public_key:pkix_verify_hostname_match_fun(https)}]}
        | maps:get(trust, Client)],
    Options = [{sync, false}, {full_result, true}, {socket_opts, [{nodelay, true}]},
        {max_body_size, 1024}, {max_header_size, 1024}] ++
        case Stream of true -> [{stream, {self, once}}]; false -> [] end,
    {ok, ID} = httpc:request(get, {URL, [{"connection", "close"}]},
        [{ssl, SSL}, {timeout, 2000}, {connect_timeout, 2000},
         {autoredirect, false}, {autoretry, 0}], Options, zev_httpc_native_probe),
    try native_result(ID, 0, erlang:monotonic_time(millisecond) + 3000, undefined)
    after httpc:cancel_request(ID, zev_httpc_native_probe) end.

native_result(ID, Bytes, Deadline, Handler) ->
    receive
        {http, {ID, stream_start, _Headers, StreamHandler}} ->
            httpc:stream_next(StreamHandler), native_result(ID, Bytes, Deadline, StreamHandler);
        {http, {ID, stream, Body}} ->
            New = Bytes + iolist_size(Body),
            true = New =< 65536,
            httpc:stream_next(Handler), native_result(ID, New, Deadline, Handler);
        {http, {ID, stream_end, _Headers}} ->
            #{outcome => ~"accepted", delivery => ~"stream", body_bytes => Bytes,
                status_received => ~"not present in documented stream messages"};
        {http, {ID, {{_, Status, _}, _Headers, Body}}} ->
            #{outcome => ~"accepted", delivery => ~"buffered", body_bytes => iolist_size(Body),
                status_received => Status};
        {http, {ID, {error, Reason}}} ->
            Outcome = case Reason of
                body_too_big -> ~"rejected";
                {body_too_long, _} -> ~"rejected";
                {header_too_long, _} -> ~"rejected";
                _ -> ~"unexpected_error"
            end,
            #{outcome => Outcome, reason => safe_term(Reason)}
    after max(1, Deadline - erlang:monotonic_time(millisecond)) ->
        #{outcome => ~"timeout", body_bytes => Bytes}
    end.

safe_term(Term) ->
    Text = unicode:characters_to_binary(io_lib:format("~P", [Term, 8])),
    case byte_size(Text) > 512 of true -> binary:part(Text, 0, 512); false -> Text end.
