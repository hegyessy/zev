%% Documentation-only Markdown directives. The framework Markdown renderer stays
%% independent of this site's displayed, tested examples.
-module(zev_docs_markdown).
-behaviour(zev_renderer).
-export([prepare/2, templates/1, render/3, metadata/2]).

prepare(Directory, #{trusted_html := true}) ->
    SnippetDirectory = filename:join(code:priv_dir(zev_docs), "docs/snippets"),
    Snippets = maps:from_list([{filename:rootname(Name, <<".txt">>), read(Path)} ||
        {Name, Path} <- zev_files:scan(SnippetDirectory)]),
    Files = [{filename:rootname(Name, <<".md">>), Path} ||
        {Name, Path} <- zev_files:scan(Directory), filename:extension(Name) =:= <<".md">>],
    Documents = maps:from_list([{Name, compile(Path, Snippets)} || {Name, Path} <- Files]),
    #{documents => Documents}.

templates(#{documents := Documents}) -> maps:keys(Documents).

render(Name, _Ctx, Options) -> maps:get(html, document(Name, Options)).
metadata(Name, Options) -> maps:get(metadata, document(Name, Options)).

document(Name, #{documents := Documents}) ->
    case maps:find(Name, Documents) of
        {ok, Document} -> Document;
        error -> error({unknown_template, Name})
    end.

compile(Path, Snippets) ->
    Source = read(Path),
    true = byte_size(Source) =< 1024 * 1024,
    Expanded = iolist_to_binary(lists:join(<<"\n">>,
        [expand(Line, Snippets) || Line <- binary:split(Source, <<"\n">>, [global])])),
    zev_markdown:compile(Expanded, #{trusted_html => true}).

expand(<<"@snippet ", _/binary>> = Line, Snippets) ->
    case re:run(Line, ~B/^@snippet ([a-zA-Z0-9_]+) "([^"]+)"( terminal)?$/,
            [{capture, [1, 2, 3], binary}]) of
        {match, [Name, Label, Terminal]} ->
            Code = case maps:find(Name, Snippets) of
                {ok, Value} -> Value;
                error -> error({unknown_docs_snippet, Name})
            end,
            Class = case Terminal of <<>> -> <<"code-block">>; _ -> <<"code-block terminal">> end,
            <<"<div class=\"", Class/binary, "\"><div class=\"code-label\">",
                (zev_view:escape(Label))/binary,
                "</div><pre tabindex=\"0\"><code>", (escape_snippet(Code))/binary,
                "</code></pre></div>">>;
        nomatch -> error({invalid_docs_snippet_directive, Line})
    end;
%% A few existing HTML callouts group several code blocks on one line. Keep
%% those layouts while migrating their surrounding prose to Markdown.
expand(Line, Snippets) -> expand_inline(Line, Snippets).

expand_inline(Line, Snippets) ->
    case re:run(Line, ~B/\{\{data\.snippets\.([a-zA-Z0-9_]+)\}\}/,
            [{capture, [0, 1], index}]) of
        {match, [{Start, Length}, {NameStart, NameLength}]} ->
            Name = binary:part(Line, NameStart, NameLength),
            Code = case maps:find(Name, Snippets) of
                {ok, Value} -> Value;
                error -> error({unknown_docs_snippet, Name})
            end,
            Prefix = binary:part(Line, 0, Start),
            Rest = binary:part(Line, Start + Length, byte_size(Line) - Start - Length),
            <<Prefix/binary, (escape_snippet(Code))/binary,
                (expand_inline(Rest, Snippets))/binary>>;
        nomatch -> Line
    end.

%% Keep each raw HTML block on one Markdown source line. Blank lines inside a
%% snippet would otherwise end the block and turn later code into Markdown.
escape_snippet(Code) ->
    binary:replace(zev_view:escape(Code), <<"\n">>, <<"&#10;">>, [global]).

read(Path) -> {ok, Data} = file:read_file(Path), unicode:characters_to_binary(Data, utf8, utf8).
