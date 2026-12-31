-module(zev_content_fixture).
-export([prepare/2, templates/1, metadata/2, render/3, render/1]).
prepare(Directory, #{directory := Expected, sources := Sources}) ->
    true = filename:absname(Directory) =:= filename:absname(Expected), Sources;
prepare(_, Options) -> Options.
templates(Options) -> maps:keys(Options).
metadata(Name, Options) -> maps:get(Name, Options).
render(Name, #{data := Data}, _) -> [<<"<article>">>, zev_view:escape(Name),
    zev_view:escape(maps:get(visitor, Data, <<>>)), <<"</article>">>].
render(#{content := Content, data := Data}) ->
    zev_view:view([<<"<layout><title>">>, zev_view:escape(maps:get(title, Data, <<>>)),
        <<"</title>">>, zev_view:content(Content), <<"</layout>">>]).
