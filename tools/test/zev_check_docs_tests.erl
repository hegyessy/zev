-module(zev_check_docs_tests).
-include_lib("eunit/include/eunit.hrl").

valid_authored_sources_test() ->
    fixture(fun(Root) ->
        ?assertEqual(#{pages => 3, documents => 3}, zev_check_docs:check(Root))
    end).

invalid_sources_test_() ->
    [{Name, fun() -> fixture(fun(Root) ->
        Source = case Path =:= page_path() of
            true -> <<"<h2 id=usage>Usage</h2>", Body/binary>>;
            false -> Body
        end,
        write(Root, Path, Source),
        try zev_check_docs:check(Root) of
            _ -> error({unexpected_success, Name})
        catch error:Reason -> ?assertEqual(Tag, element(1, Reason)) end
    end) end} || {Name, Path, Body, Tag} <- [
        {"duplicate HTML IDs", page_path(), <<"<h2 id=usage>One</h2><p id=usage>Two</p>">>, duplicate_html_id},
        {"missing displayed snippet", page_path(), <<"{{data.snippets.absent}}">>, missing_snippet},
        {"missing Markdown snippet", "docs/site/priv/views/docs/guide.md",
            <<"@snippet absent \"src/absent.erl\"">>, missing_snippet},
        {"missing page", page_path(), <<"<a href='/docs/absent'>Missing</a>">>, missing_page},
        {"missing local heading", page_path(), <<"<a href='#absent'>Missing</a>">>, missing_heading},
        {"missing destination heading", page_path(), <<"<a href='/docs/guide#absent'>Missing</a>">>, missing_heading},
        {"missing Markdown destination", "docs/site/priv/views/docs/guide.md", <<"[Missing](/docs/absent)">>, missing_page},
        {"missing history heading", page_path(), <<"<a href='/docs/release-alpha-1#absent'>Missing</a>">>, missing_heading},
        {"missing repository file", "README.md", <<"[Missing](docs/missing.md)">>, broken_repository_link},
        {"missing repository heading", "README.md", <<"[Missing](docs/notes.md#absent)">>, broken_repository_heading},
        {"unclassified document", "docs/new.md", <<"# New">>, document_classification},
        {"stale document classification", "docs/README.md", <<"| `missing.md` | Missing |">>, document_classification}
    ]].

repository_checkout_test() ->
    %% Rebar runs tests from tools/, independently of the framework's build.
    {ok, Cwd} = file:get_cwd(),
    ?assertMatch(#{pages := _, documents := _}, zev_check_docs:check(filename:dirname(Cwd))).

fixture(Fun) ->
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; Value -> Value end,
    Root = filename:join(Base, "zev docs check " ++ os:getpid() ++ " " ++
        integer_to_list(erlang:unique_integer([positive]))),
    ok = file:make_dir(Root),
    try
        write(Root, "README.md", unicode:characters_to_binary("[Notes](docs/notes.md#café-notes)\n"
            "[Guide](http://localhost:8080/docs/guide#topic)\n"
            "```\n[not a link](missing.md)\n```\n")),
        write(Root, "examples/README.md", <<"[Notes](../docs/notes.md)">>),
        write(Root, "examples/sample/README.md", <<"[Notes](../../docs/notes.md)">>),
        write(Root, "docs/README.md", <<"| `README.md` | Contributors |\n"
            "| `notes.md` | Contributors |\n| `site/README.md` | Contributors |\n">>),
        write(Root, "docs/notes.md", unicode:characters_to_binary("# Café notes\n")),
        write(Root, "docs/site/README.md", <<"[Usage](/docs/intro#usage)">>),
        write(Root, "docs/site/priv/docs/snippets/hello.txt", <<"hello">>),
        write(Root, page_path(), <<"<!doctype html><h2 id=usage>Usage</h2>"
            "<INPUT name=csrf value='a&amp;b'><a href='/docs/guide#topic'>Guide</a>"
            "<a href='/docs/release-alpha-1#changes'>History</a><a href='#usage'>Here</a>"
            "<pre>{{data.snippets.hello}} &lt;a href='/docs/absent'&gt;</pre>"
            "<!-- <a href='/docs/absent'> -->"
            "<script>const x = '<a href=/docs/absent>';</script>">>),
        write(Root, "docs/site/priv/views/docs/guide.md", <<"## Topic {#topic}\n[Usage](/docs/intro#usage)">>),
        write(Root, "docs/site/priv/views/docs/history/alpha-1.md", <<"## Changes {#changes}">>),
        write(Root, "docs/site/priv/views/docs/navigation.mustache", <<"<a href=/docs/absent>Ignored navigation</a>">>),
        Fun(Root)
    after ok = file:del_dir_r(Root) end.

page_path() -> "docs/site/priv/views/docs/intro.mustache".
write(Root, Path, Bytes) ->
    Target = filename:join(Root, Path),
    ok = filelib:ensure_dir(Target), file:write_file(Target, Bytes).
