%% Checks authored documentation, independently of rendering and server startup.
-module(zev_check_docs).
-export([check/1]).

check(Root) ->
    Views = filename:join(Root, "docs/site/priv/views/docs"),
    Samples = filename:join(Root, "docs/site/priv/docs/snippets"),
    Pages = maps:from_list([page(Path, Samples) || Path <- files(Views, "\\.(mustache|md)$"),
        filename:basename(Path, filename:extension(Path)) =/= "navigation"]),
    maps:foreach(fun(Slug, #{links := Links}) ->
        lists:foreach(fun(Link) -> site_link(Link, Slug, Slug, Pages) end, Links)
    end, Pages),
    Docs = filename:join(Root, "docs"),
    Markdown = files(Docs, "\\.md$"),
    Existing = lists:sort([relative(Path, Docs) || Path <- Markdown,
        not lists:member("site", filename:split(relative(Path, Docs))) orelse
        Path =:= filename:join(Docs, "site/README.md")]),
    Classified = lists:usort(matches(read(filename:join(Docs, "README.md")),
        <<"^\\| `([^`]+\\.md)` \\|">>, [multiline])),
    require(Classified =:= [unicode:characters_to_binary(P) || P <- Existing],
        {document_classification, Existing, Classified}),
    Pointers = [filename:join(Root, "README.md"), filename:join(Root, "examples/README.md") |
        Markdown ++ filelib:wildcard(filename:join(Root, "examples/*/README.md"))],
    lists:foreach(fun(Path) ->
        Source = re:replace(read(Path), <<"```.*?```">>, <<>>, [global, dotall, {return, binary}]),
        lists:foreach(fun(Link) ->
            site_link(Link, Path, undefined, Pages), repository_link(Link, Path)
        end, markdown_links(Source))
    end, Pointers),
    #{pages => map_size(Pages), documents => length(Existing)}.

page(Path, Samples) ->
    Source = read(Path),
    {ok, #{ids := Ids, links := Links}, _Warnings} = htmerl:sax(Source,
        [{event_fun, fun element/3}, {user_state, #{ids => [], links => []}}]),
    require(length(Ids) =:= length(lists:usort(Ids)), {duplicate_html_id, Path, Ids}),
    SnippetNames = matches(Source, <<"\\{\\{data\\.snippets\\.([^}]+)\\}\\}">>, []) ++
        matches(Source, <<"^@snippet ([a-zA-Z0-9_]+) ">>, [multiline]),
    lists:foreach(fun(Name) ->
        require(filelib:is_regular(filename:join(Samples, binary_to_list(Name) ++ ".txt")),
            {missing_snippet, Path, Name})
    end, SnippetNames),
    {AllIds, AllLinks} = case filename:extension(Path) of
        ".md" -> {Ids ++ matches(Source, <<"\\{#([A-Za-z][A-Za-z0-9_-]*)\\}">>, []),
            Links ++ markdown_links(Source)};
        _ -> {Ids, Links}
    end,
    Name = unicode:characters_to_binary(filename:basename(Path, filename:extension(Path))),
    Slug = case filename:basename(filename:dirname(Path)) of
        "history" -> <<"release-", Name/binary>>;
        _ -> Name
    end,
    {Slug, #{ids => AllIds, links => AllLinks}}.

element({startElement, _, Tag, _, Attrs}, _, State) ->
    lists:foldl(fun
        ({_, _, <<"id">>, Id}, #{ids := Ids} = S) -> S#{ids => [Id | Ids]};
        ({_, _, <<"href">>, Link}, #{links := Links} = S) when Tag =:= <<"a">> ->
            S#{links => [Link | Links]};
        (_, S) -> S
    end, State, Attrs);
element(_, _, State) -> State.

site_link(<<"http://localhost:8080/", Rest/binary>>, Source, Current, Pages) ->
    site_link(<<"/", Rest/binary>>, Source, Current, Pages);
site_link(<<"#", Anchor/binary>>, Source, Current, Pages) when Current =/= undefined ->
    require(lists:member(Anchor, maps:get(ids, maps:get(Current, Pages))),
        {missing_heading, Source, Anchor});
site_link(<<"/docs/", Rest/binary>>, Source, _, Pages) ->
    {Slug, Anchor} = split_anchor(Rest),
    Page = case maps:find(Slug, Pages) of
        {ok, Found} -> Found;
        error -> error({missing_page, Source, Slug})
    end,
    require(Anchor =:= <<>> orelse lists:member(Anchor, maps:get(ids, Page)),
        {missing_heading, Source, Rest});
site_link(_, _, _, _) -> ok.

repository_link(<<"/", _/binary>>, _) -> ok;
repository_link(<<"#", _/binary>>, _) -> ok;
repository_link(Link, Source) ->
    case re:run(Link, <<"^\\w+://">>, [unicode, ucp, {capture, none}]) of
        match -> ok;
        nomatch ->
            {Name, Anchor} = split_anchor(Link),
            Path = filename:join(filename:dirname(Source), unicode:characters_to_list(Name)),
            require(filelib:is_file(Path), {broken_repository_link, Source, Link}),
            case Anchor =/= <<>> andalso filename:extension(Path) =:= ".md" of
                true ->
                    Headings = matches(read(Path), <<"^#+ (.+)$">>, [multiline]),
                    Ids = [heading_id(H) || H <- Headings],
                    require(lists:member(Anchor, Ids), {broken_repository_heading, Source, Link});
                false -> ok
            end
    end.

heading_id(Heading) ->
    Clean = re:replace(string:lowercase(Heading), <<"[^\\w\\s-]">>, <<>>,
        [global, unicode, ucp, {return, binary}]),
    re:replace(Clean, <<"\\s+">>, <<"-">>, [global, unicode, ucp, {return, binary}]).

split_anchor(Link) ->
    case binary:split(Link, <<"#">>) of
        [Name, Anchor] -> {Name, Anchor};
        [Name] -> {Name, <<>>}
    end.

markdown_links(Source) -> matches(Source, <<"\\]\\(([^)]+)\\)">>, []).
matches(Source, Pattern, Options) ->
    case re:run(Source, Pattern, [global, unicode, {capture, [1], binary} | Options]) of
        nomatch -> [];
        {match, Found} -> [Value || [Value] <- Found]
    end.

files(Directory, Pattern) -> lists:sort(filelib:fold_files(Directory, Pattern, true,
    fun(Path, Acc) -> [Path | Acc] end, [])).
relative(Path, Root) -> filename:join(lists:nthtail(length(filename:split(Root)), filename:split(Path))).
read(Path) ->
    case file:read_file(Path) of
        {ok, Bytes} -> Bytes;
        {error, Reason} -> error({read_failed, Path, Reason})
    end.
require(true, _) -> ok;
require(false, Reason) -> error(Reason).
