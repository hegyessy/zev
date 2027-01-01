%% Optional Markdown collections reuse the ordinary view and resource pipeline.
-module(zev_collections).
-moduledoc false.
-compile(warn_missing_doc).
-include_lib("kernel/include/file.hrl").
-export([validate/2, prepare/2, directories/2]).

validate(Collections, Views) ->
    zev_options:require(is_map(Collections), config, content, expected_map),
    zev_options:require(map_size(Collections) =:= 0 orelse Views =/= false,
        content, views, required),
    maps:foreach(fun(Alias, Options) ->
        zev_options:require(is_atom(Alias), content, alias, expected_atom),
        #{engine := Default, engines := Engines} = Views,
        zev_options:require(Alias =/= mustache andalso Alias =/= Default andalso
            not maps:is_key(Alias, Engines), content, alias, renderer_alias_conflict),
        zev_options:allowed(Options, [directory, path, index, layout, layouts, max_asset_bytes], content),
        _ = relative_parts(zev_options:required(Options, directory, content)),
        Path = zev_options:required(Options, path, content),
        zev_options:require(is_binary(Path) andalso byte_size(Path) > 0,
            content, path, expected_route),
        case maps:find(index, Options) of
            error -> ok;
            {ok, Page} -> zev_options:require(is_atom(Page) andalso Page =/= false,
                content, index, expected_page_module)
        end
    end, Collections).

prepare(Module, Config) ->
    maps:fold(fun(Alias, Options, {Engines, Routes}) ->
        [dependency(M) || M <- [zev_content, zev_markdown, zev_frontmatter]],
        Directory = walk(zev_config:priv_dir(Module), relative_parts(maps:get(directory, Options))),
        try
            Snapshot = zev_content:load(Directory,
                (maps:without([directory, index], Options))#{renderer =>
                    {zev_markdown, #{frontmatter => fun zev_frontmatter:parse/1}}}),
            Index = case maps:find(index, Options) of
                error -> [];
                {ok, Page} -> [{get, zev_content:index_path(Snapshot), zev_view:page(Page)}]
            end,
            {Engines#{Alias => {zev_content, Snapshot}},
                Routes ++ Index ++ zev_content:routes(Snapshot, #{engine => Alias})}
        catch Class:Reason:Stack ->
            erlang:raise(Class, {content_prepare_failed, Alias, Reason}, Stack)
        end
    end, {#{}, []}, maps:get(content, Config, #{})).

directories(Module, Config) ->
    [filename:join([zev_config:priv_dir(Module) |
        relative_parts(maps:get(directory, Options))]) ||
        Options <- maps:values(maps:get(content, Config, #{}))].

dependency(Module) ->
    case code:ensure_loaded(Module) of
        {module, Module} -> ok;
        _ -> error({missing_dependency, Module})
    end.

%% Keep the public declaration relative: config/2 results may be passed back as
%% overrides. Resolve against the app's priv directory, including in a release.
relative_parts(Path) ->
    Parts = try
        Text = unicode:characters_to_list(Path),
        true = is_list(Text) andalso Text =/= [],
        true = filename:pathtype(Text) =:= relative,
        false = lists:member($\\, Text) orelse lists:member(0, Text),
        ["priv" | Rest] = string:split(Text, "/", all),
        true = Rest =/= [] andalso lists:all(fun(P) ->
            P =/= [] andalso P =/= "." andalso P =/= ".."
        end, Rest),
        Rest
    catch _:_ -> invalid end,
    zev_options:require(Parts =/= invalid, content, directory, expected_relative_priv_directory),
    Parts.

walk(Path, []) -> Path;
walk(Path, [Part | Rest]) ->
    Next = filename:join(Path, Part),
    case file:read_link_info(Next) of
        {ok, #file_info{type = directory}} -> walk(Next, Rest);
        {error, enoent} -> filename:join([Next | Rest]);
        _ -> error({invalid_content_directory, Next})
    end.
