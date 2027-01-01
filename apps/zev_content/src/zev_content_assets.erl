%% Collection-local file loading. Requests use prepared response maps only.
-module(zev_content_assets).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([directory/2, load/4]).

%% The configured views root may itself be an OTP priv symlink. Descending into
%% an article namespace must not follow additional symlinks outside that root.
directory(Root, Prefix) ->
    Parts = binary:split(string:trim(Prefix, trailing, "/"), <<"/">>, [global]),
    lists:foldl(fun(Part, Parent) ->
        Path = filename:join(Parent, unicode:characters_to_list(Part)),
        case file:read_link_info(Path) of
            {ok, #file_info{type = directory}} -> Path;
            {error, enoent} -> Path;
            _ -> error({invalid_content_directory, Path})
        end
    end, unicode:characters_to_list(Root), Parts).

load(Root, Articles, Limit, Styles) when is_integer(Limit), Limit > 0 ->
    Owners = maps:from_list([{Folder, Slug} ||
        {Slug, #{bundle := Folder}} <- maps:to_list(Articles), Folder =/= false]),
    {Assets, _} = lists:foldl(fun({Name, Path}, {Acc, Remaining}) ->
        case {maps:find(filename:dirname(Name), Owners), mime(Name, Styles)} of
            {{ok, Slug}, {ok, Type}} ->
                Asset = filename:basename(Name),
                case valid_name(Asset) of
                    true -> ok;
                    false -> error({invalid_content_asset_name, Name})
                end,
                {ok, #file_info{size = Size}} = file:read_file_info(Path),
                check_size(Size, Remaining, Name, Limit),
                {ok, Bytes} = file:read_file(Path),
                check_size(byte_size(Bytes), Remaining, Name, Limit),
                Hash = binary:encode_hex(crypto:hash(sha256, Bytes), lowercase),
                Response = zev_http:response(200, #{~"etag" => <<$", Hash/binary, $">>,<<"content-type">> => Type,
                    <<"cache-control">> => <<"no-cache">>,
                    <<"x-content-type-options">> => <<"nosniff">>}, Bytes),
                {Acc#{{Slug, Asset} => Response}, Remaining - byte_size(Bytes)};
            _ -> {Acc, Remaining}
        end
    end, {#{}, Limit}, zev_files:scan(Root)),
    Assets;
load(_, _, Limit, _) -> error({invalid_content_asset_limit, Limit}).

check_size(Size, Remaining, Name, Limit) ->
    case Size =< Remaining of
        true -> ok;
        false -> error({content_asset_size_limit, Name, Limit})
    end.
valid_name(Name) ->
    re:run(Name, ~B"^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\z", [{capture, none}]) =:= match.

%% Bound collections additionally publish developer-owned adjacent CSS.
%% Template sources, scripts, and other active documents stay private.
mime(Name, Styles) ->
    case string:lowercase(filename:extension(Name)) of
        <<".png">> -> {ok, <<"image/png">>};
        <<".jpg">> -> {ok, <<"image/jpeg">>};
        <<".jpeg">> -> {ok, <<"image/jpeg">>};
        <<".gif">> -> {ok, <<"image/gif">>};
        <<".webp">> -> {ok, <<"image/webp">>};
        <<".avif">> -> {ok, <<"image/avif">>};
        <<".ico">> -> {ok, <<"image/x-icon">>};
        <<".css">> when Styles -> {ok, ~"text/css; charset=utf-8"};
        _ -> unsupported
    end.
