-module(zev_assets).
-moduledoc """
Static routes and URL lookup from resource snapshots.

The bundle loads files at startup; `url/2` resolves logical names in the request's
snapshot, which also supplies asset routes. Direct `zev_web` applications can
use `routes/1` without request-time disk reads.

Static-prefix files gain logical names; `priv/public` files use fixed root URLs
without lookup aliases.
""".
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([routes/1, prepare/2, url/2, format_error/2]).

%% URLs and handlers come from the same resource snapshot, never a request-time scan.
-doc """
Returns an unescaped binary asset URL from request context. For example,
`url(Ctx, ~"site.css")` resolves the configured prefix or manifest mapping.
Missing names/context raise `{unknown_asset, Name}`; no disk lookup or guessed
fallback. Apply normal renderer escaping.
""".
-spec url(map(), binary()) -> binary().
url(#{assets := #{urls := Urls}}, Name) when is_binary(Name) ->
    case maps:find(Name, Urls) of
        {ok, Url} -> Url;
        error -> error({unknown_asset, Name})
    end;
url(_, Name) -> error({unknown_asset, Name}).

-doc """
Loads GET declarations for `zev_web:compile/1`; `false` returns no routes.
Resolved options require `directory`, binary `prefix`, and `max_bytes`;
`public_directory` defaults to `false`, `compress` to `true`.
`zev:config/1` provides these under `static`; no manifest is applied here.

`include` defaults to `[]`: a list of zero-argument functions returning maps of
logical binary names to binary contents. For example,
`include => [fun zev_live:assets/0]` adds the installed live component client. Each
included asset is served at `<prefix>/<name>`, uses `Cache-Control: no-cache`,
and shares the byte budget, compression, URL lookup, and conditional requests.
Functions run during preparation, including resource reload. Duplicate URLs or
logical names already supplied by a manifest are rejected. `false` disables
all static routes and skips included asset functions.

Original bytes must fit the total memory budget; spare capacity may hold gzip.
Handlers negotiate encoding/ETags/conditional requests. Unfingerprinted files
use `Cache-Control: no-cache`. Invalid names, unreadable files, or budget excess
raise loading errors. Hidden entries/symlinks are excluded, except explicitly
allowed `.well-known` directories.
""".
-spec routes(false | map()) -> [zev_web:route()].
routes(Options) -> element(1, prepare(Options, false)).

-doc false.
prepare(Static, ManifestOptions) ->
    Manifest = manifest(ManifestOptions),
    prepare_static(Static, ManifestOptions, Manifest).

manifest(false) -> false;
manifest(#{file := Path}) ->
    case code:ensure_loaded(zev_asset_manifest) of
        {module, zev_asset_manifest} -> ok;
        _ -> error({missing_dependency, zev_asset_manifest})
    end,
    case file:read_file(Path) of
        {ok, Json} -> zev_asset_manifest:decode(Json);
        {error, Reason} -> error({asset_manifest_file, Path, Reason})
    end.

prepare_static(false, false, false) -> {[], #{}};
prepare_static(false, #{base := Base}, Manifest) ->
    {[], #{urls => zev_asset_manifest:urls(Manifest, Base)}};
prepare_static(#{directory := Directory, prefix := Prefix, max_bytes := Limit} = Options,
        ManifestOptions, Manifest) ->
    case Manifest of
        false -> ok;
        _ ->
            %% The explicitly configured root and manifest descendants must be
            %% real directories. Rebar's application-path ancestors may be links.
            case file:read_link_info(Directory) of
                {ok, #file_info{type = directory}} -> ok;
                _ -> error({invalid_asset_manifest, {invalid_static_directory, Directory}})
            end
    end,
    Prefixed = [{<<Prefix/binary, "/", Name/binary>>, Name, Path} ||
        {Name, Path} <- zev_files:scan(Directory,
            #{hidden_directories => [~".well-known"]})],
    Public = case maps:get(public_directory, Options, false) of
        false -> [];
        PublicDirectory -> [{<<"/", Name/binary>>, Name, Path} ||
            {Name, Path} <- zev_files:scan(PublicDirectory,
                #{hidden_directories => [~".well-known"]})]
    end,
    Included = lists:append([include_assets(Fun(), Prefix) ||
        Fun <- maps:get(include, Options, [])]),
    Sources = Prefixed ++ Public ++ Included,
    unique_urls(Sources),
    Urls0 = case Manifest of
        false -> maps:from_list([{Name, Url} || {Url, Name, _} <- Prefixed]);
        _ -> zev_asset_manifest:urls(Manifest, maps:get(base, ManifestOptions, Prefix))
    end,
    Urls = lists:foldl(fun({Url, Name, _}, Acc) ->
        case maps:is_key(Name, Acc) of
            true -> error({duplicate_asset_name, Name});
            false -> Acc#{Name => Url}
        end
    end, Urls0, Included),
    %% Reserve every original before spending spare capacity on optional variants.
    {Files, Spare} = lists:mapfoldl(fun(File, Remaining) ->
        load(File, Remaining, Limit)
    end, Limit, Sources),
    Immutable = verify_manifest(Directory, Prefix, Manifest, Files),
    {Routes, _} = lists:mapfoldl(fun({Url, Name, Body}, Remaining) ->
        Cache = case maps:is_key(Url, Immutable) of
            true -> ~"public, max-age=31536000, immutable";
            false -> ~"no-cache"
        end,
        Headers = #{<<"content-type">> => mime(Url), <<"cache-control">> => Cache,
                    <<"vary">> => <<"Accept-Encoding">>},
        Identity = representation(Body, Headers),
        {Variants, Left} = case gzip(Name, Body, Remaining, maps:get(compress, Options, true)) of
            false -> {#{identity => Identity}, Remaining};
            Compressed ->
                Encoded = representation(Compressed, Headers#{<<"content-encoding">> => <<"gzip">>}),
                {#{identity => Identity, gzip => Encoded}, Remaining - byte_size(Compressed)}
        end,
        Handler = fun(#{request := #{headers := Request}}) -> respond(Request, Variants) end,
        {{get, Url, Handler}, Left}
    end, Spare, Files),
    {Routes, #{prefix => Prefix, urls => Urls}}.

unique_urls(Sources) ->
    lists:foldl(fun({Url, _, _}, Seen) ->
        case maps:is_key(Url, Seen) of
            true -> error({duplicate_route, ~"GET"}, none,
                [{error_info, #{module => zev_errors, cause => #{path => Url}}}]);
            false -> Seen#{Url => true}
        end
    end, #{}, Sources),
    ok.

verify_manifest(_, _, false, _) -> #{};
verify_manifest(Directory, Prefix, Manifest, Loaded) ->
    Build = zev_asset_manifest:build(Manifest),
    ok = zev_asset_manifest:verify(Manifest, filename:join(Directory, Build)),
    Bodies = maps:from_list([{Url, Body} || {Url, _, Body} <- Loaded]),
    maps:from_list([begin
        Url = <<Prefix/binary, "/", Build/binary, "/", Path/binary>>,
        case maps:find(Url, Bodies) of
            {ok, Body} ->
                Actual = #{bytes => byte_size(Body),
                    sha256 => binary:encode_hex(crypto:hash(sha256, Body), lowercase)},
                case Actual =:= Expected of
                    true -> ok;
                    false -> error({invalid_asset_manifest, {loaded_file_mismatch, Path}})
                end;
            error -> error({invalid_asset_manifest, {missing_loaded_file, Path}})
        end,
        {Url, true}
    end || {Path, Expected} <- maps:to_list(zev_asset_manifest:files(Manifest))]).

include_assets(Assets, Prefix) ->
    zev_options:require(is_map(Assets) andalso lists:all(fun({Name, Body}) ->
        is_binary(Name) andalso is_binary(Body)
    end, maps:to_list(Assets)), static, include, expected_binary_asset_map),
    [{<<Prefix/binary, "/", Name/binary>>, Name, {included, Body}} ||
        {Name, Body} <- maps:to_list(Assets)].

load({Url, Name, {included, Body}}, Remaining, Limit) ->
    validate_name(Name, ~"included asset"),
    within_limit(byte_size(Body), Remaining, Limit, Name),
    {{Url, Name, Body}, Remaining - byte_size(Body)};
load({Url, Name, Path}, Remaining, Limit) ->
    validate_name(Name, Path),
    {ok, Info} = file:read_file_info(Path),
    within_limit(Info#file_info.size, Remaining, Limit, Path),
    {ok, Body} = file:read_file(Path),
    %% A trusted build process may have changed the file since the size check.
    within_limit(byte_size(Body), Remaining, Limit, Path),
    {{Url, Name, Body}, Remaining - byte_size(Body)}.

validate_name(Name, Path) ->
    %% "@" covers retina names such as icon@2x.png; it is a literal URL path character.
    Valid = re:run(Name, ~B"^[a-zA-Z0-9_.@-]+(/[a-zA-Z0-9_.@-]+)*\z",
        [{capture, none}]) =:= match andalso
        lists:all(fun(Segment) -> Segment =/= ~"." andalso Segment =/= ~".." end,
            binary:split(Name, ~"/", [global])),
    case Valid of
        true -> ok;
        false -> error({invalid_static_name, Name}, none,
            [{error_info, #{module => zev_errors, cause => Path}}])
    end.

%% Preserve the existing OTP formatter entry point.
-doc false.
format_error(Reason, Stack) -> zev_errors:format_error(Reason, Stack).

within_limit(Size, Remaining, _, _) when Size =< Remaining -> ok;
within_limit(Size, Remaining, Limit, Path) ->
    error({static_size_limit, Limit}, none,
        [{error_info, #{module => zev_errors,
            cause => #{path => Path, size => Size, remaining => Remaining}}}]).

gzip(Name, Body, Spare, true) when byte_size(Body) >= 1024, Spare > 0 ->
    case filename:basename(Name) =:= ~"apple-app-site-association" orelse
        lists:member(filename:extension(Name),
        [<<".css">>, <<".js">>, <<".mjs">>, <<".html">>, <<".txt">>, <<".json">>, <<".svg">>,
         ~".webmanifest", ~".xml", ~".map"]) of
        true ->
            Compressed = zlib:gzip(Body),
            case byte_size(Compressed) =< Spare andalso
                byte_size(Compressed) * 100 =< byte_size(Body) * 95 of
                true -> Compressed;
                false -> false
            end;
        false -> false
    end;
gzip(_, _, _, _) -> false.

representation(Body, Headers) ->
    Tag = binary:encode_hex(crypto:hash(sha256, Body)),
    {Tag, zev_http:response(200, Headers#{<<"etag">> => <<"\"", Tag/binary, "\"">>}, Body)}.

respond(Headers, Variants) ->
    case parse_headers(Headers) of
        invalid -> failure(400);
        {Encoding, Match, NoneMatch} ->
            case select(Encoding, Variants) of
                none -> failure(406);
                {Tag, Response} ->
                    case matches(Match, Tag, strong, true) of
                        false -> empty(412, Response);
                        true ->
                            case matches(NoneMatch, Tag, weak, false) of
                                true -> empty(304, Response);
                                false -> Response
                            end
                    end
            end
    end.

%% Keep parsing failures separate from application errors. Cowlib already owns
%% the HTTP grammar; no second parser for quoted tags or quality values here.
parse_headers(Headers) ->
    try
        {parse(<<"accept-encoding">>, fun cow_http_hd:parse_accept_encoding/1, Headers),
         parse(<<"if-match">>, fun cow_http_hd:parse_if_match/1, Headers),
         parse(<<"if-none-match">>, fun cow_http_hd:parse_if_none_match/1, Headers)}
    catch error:_ -> invalid
    end.

parse(Name, Parser, Headers) ->
    case maps:find(Name, Headers) of
        error -> undefined;
        {ok, Value} -> Parser(list_to_binary(string:trim(binary_to_list(Value), both, " \t")))
    end.

select(undefined, Variants) -> maps:get(identity, Variants);
select(Encodings, Variants) ->
    %% Repeated coding names use their lowest weight so an explicit exclusion
    %% is never undone by another occurrence of the same coding.
    Weights = lists:foldl(fun({Name, Q}, Acc) ->
        Acc#{Name => min(Q, maps:get(Name, Acc, Q))}
    end, #{}, Encodings),
    Wildcard = maps:get(<<"*">>, Weights, 0),
    Gzip = maps:get(<<"gzip">>, Weights, Wildcard),
    %% Unlisted identity is an acceptable fallback, except when *;q=0 excludes
    %% it. Cowlib weights are 0..1000; 1 is the lowest positive fallback.
    %% An explicit identity weight participates in preference ordering.
    Identity = maps:get(<<"identity">>, Weights,
        case maps:find(<<"*">>, Weights) of {ok, 0} -> 0; _ -> 1 end),
    case maps:is_key(gzip, Variants) andalso Gzip > 0 andalso Gzip >= Identity of
        true -> maps:get(gzip, Variants);
        false when Identity > 0 -> maps:get(identity, Variants);
        false -> none
    end.

matches(undefined, _, _, Default) -> Default;
matches('*', _, _, _) -> true;
matches(Tags, Tag, strong, _) -> lists:member({strong, Tag}, Tags);
matches(Tags, Tag, weak, _) -> lists:keymember(Tag, 2, Tags).

empty(Status, #{headers := Headers}) ->
    zev_http:response(Status, maps:with([<<"cache-control">>, <<"etag">>, <<"vary">>], Headers), <<>>).

failure(Status) ->
    zev_http:response(Status, #{<<"cache-control">> => <<"no-store">>,
        <<"vary">> => <<"Accept-Encoding">>}, <<>>).

mime(~"/apple-app-site-association") -> ~"application/json";
mime(~"/.well-known/apple-app-site-association") -> ~"application/json";
mime(Name) ->
    case string:lowercase(filename:extension(Name)) of
        ~".htm" -> ~"text/html; charset=utf-8";
        ~".csv" -> ~"text/csv; charset=utf-8";
        <<".css">> -> <<"text/css; charset=utf-8">>;
        <<".mjs">> -> <<"text/javascript; charset=utf-8">>;
        <<".js">> -> <<"text/javascript; charset=utf-8">>;
        <<".html">> -> <<"text/html; charset=utf-8">>;
        <<".txt">> -> <<"text/plain; charset=utf-8">>;
        <<".json">> -> <<"application/json">>;
        ~".webmanifest" -> ~"application/manifest+json";
        ~".xml" -> ~"application/xml";
        ~".map" -> ~"application/json";
        ~".pdf" -> ~"application/pdf";
        ~".mp4" -> ~"video/mp4";
        ~".webm" -> ~"video/webm";
        ~".mp3" -> ~"audio/mpeg";
        ~".wasm" -> ~"application/wasm";
        <<".svg">> -> <<"image/svg+xml">>;
        <<".png">> -> <<"image/png">>;
        <<".jpg">> -> <<"image/jpeg">>;
        <<".jpeg">> -> <<"image/jpeg">>;
        <<".gif">> -> <<"image/gif">>;
        <<".avif">> -> <<"image/avif">>;
        <<".webp">> -> <<"image/webp">>;
        <<".ico">> -> <<"image/x-icon">>;
        <<".woff">> -> <<"font/woff">>;
        <<".ttf">> -> <<"font/ttf">>;
        <<".otf">> -> <<"font/otf">>;
        <<".woff2">> -> <<"font/woff2">>;
        _ -> <<"application/octet-stream">>
    end.
