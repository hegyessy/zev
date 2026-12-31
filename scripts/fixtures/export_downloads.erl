%% Run in one process as shown in docs/design/routing.md.
-module(export_downloads).
-moduledoc false.
-export([run/0]).

run() ->
    Jobs = ets:new(exports, [private]),
    Download = fun(#{params := Params} = Ctx) ->
        serve(Jobs, zev_http:param(~"job", Ctx), pieces(Params))
    end,
    App = zev_web:compile([
        {get, ~"/exports/:job", fun(Ctx) ->
            case ets:member(Jobs, zev_http:param(~"job", Ctx)) of
                true -> zev_http:text(~"Ready");
                false -> missing()
            end
        end},
        {post, ~"/exports/:job/retry", fun(_) -> zev_http:text(~"Retry requested") end},
        {get, ~"/exports/:job/:file", Download},
        {get, ~"/exports/:job/:year/:month/:file", Download}
    ]),
    Request = fun(Method, Suffix) ->
        Path = <<"/exports/job_42", Suffix/binary>>,
        zev_web:handle(App, zev_web:request(Method, Path))
    end,
    #{status := 404} = Request(get, ~"/summary.csv"),
    true = ets:insert(Jobs, {~"job_42", #{
        [~"summary.csv"] => ~"count\n7\n",
        [~"2026", ~"oct", ~"report.csv"] => ~"sales\n42\n",
        [~"oct", ~"report.csv"] => ~"sales\n42\n",
        [~"%2F"] => ~"literal percent"
    }}),
    #{status := 200, body := ~"Ready"} = Request(get, <<>>),
    #{status := 200, body := ~"count\n7\n"} = Request(get, ~"/summary.csv"),
    #{status := 200, body := ~"sales\n42\n"} = Request(get, ~"/2026/oct/report.csv"),
    #{status := 200, body := ~"literal percent"} = Request(get, ~"/%252F"),
    #{status := 404} = zev_web:handle(App, zev_web:request(get, ~"/exports/job_43/summary.csv")),
    [#{status := 404} = Request(get, Path) || Path <- [
        ~"/absent.csv", ~"/oct/report.csv", ~"/", ~"/summary.csv/", ~"/2026//report.csv"]],
    [#{status := 400} = Request(get, Path) || Path <- [
        ~"/%2F", ~"/%5C", ~"/.", ~"/%2e%2e", ~"/%", ~"/%GG", ~"/%00"]],
    #{status := 405, headers := #{~"allow" := ~"OPTIONS, POST"}} = Request(get, ~"/retry"),
    Allow = ~"GET, HEAD, OPTIONS",
    #{status := 405, headers := #{~"allow" := Allow}} = Request(post, ~"/summary.csv"),
    #{status := 204, headers := #{~"allow" := Allow}} = Request(options, ~"/summary.csv"),
    #{status := 200} = Request(head, ~"/summary.csv"),
    true = ets:delete(Jobs),
    io:format("Export download checks passed.~n").

pieces(#{~"year" := Year, ~"month" := Month, ~"file" := File}) -> [Year, Month, File];
pieces(#{~"file" := File}) -> [File].

serve(Jobs, Job, Pieces) ->
    case ets:lookup(Jobs, Job) of
        [{Job, #{Pieces := Bytes}}] ->
            zev_http:response(200, #{~"content-type" => ~"text/csv"}, Bytes);
        _ -> missing()
    end.

missing() -> zev_http:text(404, ~"Not Found").
