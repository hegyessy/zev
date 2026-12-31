%% The bundle adapts its prepared application to the independent static exporter.
-module(zev_export).
-moduledoc false.
-compile(warn_missing_doc).
-export([export/3]).

export(Module, Directory, Options) ->
    zev_options:allowed(Options, [pages, collections, prefix, overrides], export),
    Pages = zev_options:required(Options, pages, export),
    zev_options:require(is_list(Pages) andalso lists:all(fun is_binary/1, Pages),
        export, pages, expected_path_list),
    Collections = maps:get(collections, Options, []),
    zev_options:require(is_list(Collections) andalso lists:all(fun is_atom/1, Collections),
        export, collections, expected_alias_list),
    Overrides = maps:get(overrides, Options, #{}),
    zev_options:require(is_map(Overrides), export, overrides, expected_map),
    case code:ensure_loaded(zev_static) of
        {module, zev_static} -> ok;
        _ -> error({missing_optional_package, zev_static})
    end,
    Config = zev_config:resolve(Module, Overrides),
    lists:foreach(fun(Key) ->
        case maps:get(Key, Config) of
            false -> ok;
            _ -> error({unsupported_export_configuration, Key})
        end
    end, [sessions, asset_manifest]),
    Declared = maps:get(content, Config),
    lists:foreach(fun(Alias) ->
        zev_options:require(maps:is_key(Alias, Declared),
            export, collections, {unknown_collection, Alias})
    end, Collections),
    {App, #{assets := Assets, collections := Engines}} = zev_setup:prepare(
        Module, Module:routes(), Config, zev_browser:prepare(Module, false)),
    Selected = lists:append([collection(Alias, Declared, Engines) || Alias <- Collections]),
    Entries = lists:usort([{page, Path} || Path <- Pages] ++
        [{asset, Path} || Path <- Assets] ++ Selected),
    zev_static:export(Directory, Entries, fun(Path) -> render(App, Path) end,
        maps:with([prefix], Options)).

collection(Alias, Declared, Engines) ->
    {zev_content, Snapshot} = maps:get(Alias, Engines),
    Index = case maps:is_key(index, maps:get(Alias, Declared)) of
        true -> [{page, zev_content:index_path(Snapshot)}];
        false -> []
    end,
    Index ++ zev_content:entries(Snapshot).

render(App, Path) ->
    Request = zev_web:request(get, Path),
    Response = try App(#{request => Request, params => #{}, state => #{}})
    catch Class:Reason:Stack ->
        erlang:raise(error, {export_response, Path, {Class, Reason}}, Stack)
    end,
    case is_map(Response) of
        false -> error({export_response, Path, invalid_response});
        true -> ok
    end,
    case lists:sort(maps:keys(maps:without([status, headers, body], Response))) of
        [] -> ok;
        Fields -> error({export_response, Path, {unsupported_fields, Fields}})
    end,
    try zev_http:validate(Response)
    catch Class2:Reason2:Stack2 ->
        erlang:raise(error, {export_response, Path, {Class2, Reason2}}, Stack2)
    end,
    #{status := Status, headers := Headers, body := Body} = Response,
    case Status of
        200 -> ok;
        _ -> error({export_response, Path, {status, Status}})
    end,
    case maps:get(~"content-encoding", Headers, ~"identity") of
        ~"identity" -> Body;
        Encoding -> error({export_response, Path, {content_encoding, Encoding}})
    end.
