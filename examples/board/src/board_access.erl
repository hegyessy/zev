%% Each file names a high-entropy access token by its SHA-256 digest.
%% Read the current grant on every authorization, including receipt recovery.
-module(board_access).
-moduledoc false.
-export([verify/1, valid/1, session/1]).

verify(Token) when is_binary(Token), byte_size(Token) =:= 64 ->
    Digest = binary:encode_hex(crypto:hash(sha256, Token), lowercase),
    case actor(Digest) of
        {ok, Id} -> {ok, {Id, Digest}};
        _ -> {error, forbidden}
    end;
verify(_) -> {error, forbidden}.

actor(Digest) ->
    File = filename:join([os:getenv("BOARD_DIR"), "credentials", binary_to_list(Digest)]),
    case file:read_file(File) of
        {ok, Id} when byte_size(Id) > 0, byte_size(Id) =< 64 ->
            case re:run(Id, ~S"^[a-zA-Z0-9_-]+\z", [{capture, none}]) of
                match -> {ok, Id};
                nomatch -> denied
            end;
        _ -> denied
    end.

valid({Id, Digest}) -> actor(Digest) =:= {ok, Id}.

session(Ctx) ->
    case zev_session:get(grant, Ctx) of
        {Id, _} = Grant ->
            Guard = zev_session:guard(Ctx),
            case valid(Grant) of
                true -> {ok, {Id, fun() -> Guard() andalso valid(Grant) end}};
                false -> denied
            end;
        _ -> denied
    end.
