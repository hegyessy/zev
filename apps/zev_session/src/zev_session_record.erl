%% Internal, clock-independent record policy shared by session adapters.
%% Each backend owns atomicity, expiry checks, storage, and its clock source.
-module(zev_session_record).
-moduledoc false.
-compile(warn_missing_doc).
-export([new/4, touch/3, save/4, snapshot/1, valid_new/4, valid_data/2]).

new(Data, Csrf, Now, #{absolute_timeout_ms := Absolute, idle_timeout_ms := Idle}) ->
    #{data => detach(Data), csrf => Csrf, version => 1, absolute => Now + Absolute,
      deadline => Now + min(Absolute, Idle)}.
touch(#{absolute := Absolute} = Row, Now, #{idle_timeout_ms := Idle}) ->
    Row#{deadline => min(Absolute, Now + Idle)}.
save(#{version := Version} = Row, Data, Now, Config) ->
    touch(Row#{data => detach(Data), version => Version + 1}, Now, Config).
snapshot(Row) -> maps:with([data, csrf, version], Row).

valid_new({Namespace, Hash}, Data, Csrf, Config) when is_binary(Namespace),
    byte_size(Namespace) > 0, byte_size(Namespace) =< 128, is_binary(Hash),
    byte_size(Hash) =:= 32, is_binary(Csrf), byte_size(Csrf) =:= 64 -> valid_data(Data, Config);
valid_new(_, _, _, _) -> {error, invalid}.
valid_data(Data, #{max_data_bytes := Max}) when is_map(Data) ->
    case erlang:external_size(Data) =< Max of true -> ok; false -> {error, too_large} end;
valid_data(_, _) -> {error, invalid}.

%% A tiny sub-binary must not retain an entire request body. This decodes only
%% our own bounded serialization, never client-supplied Erlang term bytes.
detach(Data) -> binary_to_term(term_to_binary(Data), [safe]).
