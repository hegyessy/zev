-module(zev_docs_page).
-behaviour(zev_page).
-export([get/1, render/1]).

get(#{params := Params, state := #{docs := #{catalog := Catalog, snippets := Snippets}}}) ->
    Slug = maps:get(<<"slug">>, Params, <<"overview">>),
    %% A fixed catalog chooses templates; URL input never becomes a filename or atom.
    case [Page || #{slug := S} = Page <- Catalog, S =:= Slug] of
        [Page] ->
            Data = maps:merge(Page, zev_docs_catalog:neighbors(Slug, Catalog)),
            Navigation = zev_docs_catalog:navigation(Slug, Catalog),
            {render, Data#{navigation => #{
                desktop => #{name => ~"docs-desktop-navigation", groups => Navigation, searchable => true},
                mobile => #{name => ~"docs-mobile-navigation", groups => Navigation}},
                snippets => Snippets, home => Slug =:= <<"overview">>}};
        [] -> zev_http:text(404, <<"Documentation page not found">>)
    end.

render(#{data := #{template := Template} = Data} = Ctx) ->
    zev_view:template(Ctx, Template, #{engine => maps:get(engine, Data, mustache), layout => zev_docs_layout}).
