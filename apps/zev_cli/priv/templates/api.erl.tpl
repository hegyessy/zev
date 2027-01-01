-module(@@MODULE@@).
-moduledoc false.
-export([get/1, post/1]).

%% Public, stateless example. Add authentication before accessing private data.
get(_) -> zev_http:json(#{name => ~"@@NAME@@"}).

post(Ctx) ->
    case zev_api:json_body(Ctx) of
        {ok, #{~"message" := Text}} when is_binary(Text), byte_size(Text) > 0,
                byte_size(Text) =< 256 ->
            zev_http:json(#{bytes => byte_size(Text)});
        {ok, _} -> zev_api:invalid(#{~"message" => expected_text});
        {error, Response} -> Response
    end.
