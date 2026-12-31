-module(zev_index).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/2, name/2, sql/2]).

%% Both adapters verify their journal against the live schema before
%% comparing the installed names with the requested declarations.
-doc false.
plan(Schemas, Installed) ->
    Tables = lists:sort([{T, maps:get(indexes, Spec, [])}
                         || _ := #{table := T} = Spec <- Schemas]),
    lists:flatmap(fun({T, Indexes}) ->
        Existing = maps:get(atom_to_binary(T), Installed, []),
        Wanted = [{name(T, I), I} || I <- Indexes],
        case Existing -- [N || {N, _} <- Wanted] of
            [] -> [{index, T, I} || {N, I} <- Wanted, not lists:member(N, Existing)];
            _ -> throw({schema, {incompatible_schema, T}})
        end
    end, Tables).

%% Ordinal names would change when declarations move. Include the full
%% definition in the digest and stay within PostgreSQL's 63-byte limit.
-doc false.
name(T, #{on := Keys} = Index) ->
    Parts = [atom_to_binary(K) || K <- [T | Keys]],
    Label = iolist_to_binary(lists:join("_", Parts)),
    Prefix = binary:part(Label, 0, min(24, byte_size(Label))),
    Filters = [atom_to_binary(K) || K <- null_fields(Index)],
    Canonical = [lists:join(",", Parts), ":", lists:join(",", Filters)],
    <<Id:16/binary, _/binary>> = crypto:hash(sha256, Canonical),
    <<"_zev_", Prefix/binary, "_", (binary:encode_hex(Id, lowercase))/binary>>.

null_fields(Index) -> lists:sort(maps:keys(maps:get(where, Index, #{}))).

-doc false.
sql(T, Index) ->
    ["CREATE INDEX ", name(T, Index), " ", definition(T, Index)].

definition(T, #{on := Keys} = Index) ->
    Nulls = [[ident(K), " IS NULL"] || K <- null_fields(Index)],
    ["ON ", ident(T), " (", lists:join(", ", [ident(K) || K <- Keys]), ")",
     [[" WHERE ", lists:join(" AND ", Nulls)] || Nulls =/= []]].

ident(K) -> [$", atom_to_binary(K), $"].
