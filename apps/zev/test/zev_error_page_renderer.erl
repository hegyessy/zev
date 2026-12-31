-module(zev_error_page_renderer).
-behaviour(zev_renderer).
-export([prepare/2, render/3]).
prepare(Directory, Options) ->
    case maps:find(observer, Options) of
        {ok, Pid} -> Pid ! error_renderer_prepared;
        error -> ok
    end,
    {ok, Source} = file:read_file(filename:join(Directory, "error.txt")),
    case Source of ~"broken" -> error(invalid_error_template); _ -> ok end,
    Options#{source => Source}.
render(~"error", _, #{source := Source}) -> Source;
render(~"normal", _, _) -> ~"normal".
