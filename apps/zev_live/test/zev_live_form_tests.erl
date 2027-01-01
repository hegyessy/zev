-module(zev_live_form_tests).
-include_lib("eunit/include/eunit.hrl").

json_fields_test() ->
    Fields = #{~"title" => ~"Zoë", ~"teams" => [~"garden", ~"orchard"]},
    {ok, #{~"fields" := Fields}} = decode_json(Fields, limits()),
    [begin
        ?assertEqual({error, 400}, decode_json(#{~"value" => Invalid}, limits()))
    end || Invalid <- [[], 1, true, null, #{~"data" => ~"untrusted file"}, [~"ok", false]]],
    ?assertEqual({error, 413}, decode_json(#{~"teams" => [~"a", ~"b", ~"c"]},
        (limits())#{max_fields => 2})),
    ?assertEqual({error, 413}, decode_json(#{~"name" => ~"éé"}, (limits())#{field_bytes => 3})).

multipart_files_and_repeated_fields_test() ->
    %% Byte content is binary, may include NUL/non-UTF8, and is never decoded as
    %% text. Names and content types remain untrusted application metadata.
    Bytes = <<0, 255, 13, 10, "--almost-boundary", 0>>,
    Parts = [{~"team", ~"garden"}, {~"team", ~"orchard"},
        {~"attachment", ~"../notes.bin", ~"application/octet-stream", Bytes},
        {~"attachment", ~"empty.txt", ~"text/plain", <<>>}],
    {ok, #{~"fields" := Fields, ~"region" := ~"editor"}} = multipart(Parts, limits()),
    ?assertEqual([~"garden", ~"orchard"], maps:get(~"team", Fields)),
    ?assertEqual([#{filename => ~"../notes.bin", content_type => ~"application/octet-stream", data => Bytes},
        #{filename => ~"empty.txt", content_type => ~"text/plain", data => <<>>}],
        maps:get(~"attachment", Fields)),
    ?assertEqual({error, 413}, multipart(Parts, (limits())#{upload_bytes => 3})),
    ?assertEqual({error, 413}, multipart(Parts, (limits())#{max_fields => 3})),
    ?assertEqual({error, 413}, multipart(Parts, (limits())#{request_bytes => 50})).

malformed_multipart_test() ->
    Ctx = multipart_context([{~"name", ~"Ada"}]),
    #{request := Req = #{body := Body, headers := Headers}} = Ctx,
    ?assertEqual({error, 400}, zev_live_form:decode(Ctx#{request := Req#{body :=
        binary:part(Body, 0, byte_size(Body) - 10)}}, limits())),
    ?assertEqual({error, 400}, zev_live_form:decode(Ctx#{request := Req#{headers :=
        maps:remove(~"x-zev-event", Headers)}}, limits())),
    Duplicate = binary:replace(Body, ~"Content-Disposition:",
        ~"Content-Type: text/plain\r\nContent-Type: text/plain\r\nContent-Disposition:"),
    ?assertEqual({error, 400}, zev_live_form:decode(Ctx#{request := Req#{body := Duplicate}}, limits())),
    ?assertEqual({error, 400}, multipart([{~"name", <<255>>}], limits())).

limits() -> zev_live_config:limits().
decode_json(Fields, Limits) ->
    zev_live_form:decode(#{request => #{headers => #{~"content-type" => ~"application/json; charset=utf-8"},
        body => iolist_to_binary(json:encode((metadata())#{~"fields" => Fields}))}}, Limits).
metadata() -> #{~"op" => ~"event", ~"connection" => ~"opaque", ~"seq" => 1, ~"instance" => 1,
    ~"event" => ~"save", ~"region" => ~"editor"}.
multipart(Parts, Limits) -> zev_live_form:decode(multipart_context(Parts), Limits).
multipart_context(Parts) ->
    Boundary = ~"test-boundary",
    Body = iolist_to_binary([[part(P, Boundary) || P <- Parts], ~"\r\n--", Boundary, ~"--\r\n"]),
    #{request => #{body => Body, headers => #{
        ~"content-type" => <<"multipart/form-data; boundary=\"", Boundary/binary, "\"">>,
        ~"x-zev-event" => iolist_to_binary(json:encode(metadata()))}}}.
part({Name, Value}, Boundary) ->
    [~"\r\n--", Boundary, ~"\r\nContent-Disposition: form-data; name=\"", Name,
        ~"\"\r\n\r\n", Value];
part({Name, Filename, ContentType, Data}, Boundary) ->
    [~"\r\n--", Boundary, ~"\r\nContent-Disposition: form-data; name=\"", Name,
        ~"\"; filename=\"", Filename, ~"\"\r\nContent-Type: ", ContentType, ~"\r\n\r\n", Data].

browser_fields_test() ->
    #{request := #{body := <<"\r\n", Body/binary>>, headers := Headers} = Req} =
        multipart_context([{~"name", ~"Ada"}]),
    Single = #{~"fields" => #{~"name" => ~"Ada"}},
    {ok, Multi} = zev_live_form:decode(#{request => Req#{body => Body}}, limits()),
    {ok, Json} = decode_json(#{~"name" => [~"Ada"]}, limits()),
    ?assertEqual(Single, maps:with([~"fields"], Multi)),
    ?assertEqual(Single, maps:with([~"fields"], Json)),
    Bad = ~B|{"op":"event","op":"event"}|,
    ?assertEqual({error, 400}, zev_live_form:decode(#{request =>
        Req#{headers => Headers#{~"x-zev-event" => Bad}}}, limits())),
    lists:foreach(fun(Data) ->
        ?assertEqual({error, 400}, zev_live_form:decode(#{request =>
            #{headers => #{~"content-type" => ~"application/json"}, body => Data}}, limits()))
    end, [Bad, ~B|{"fields":{"a":"x","a":"y"}}|, ~"{}{}"]).
