%% Copy canonical guide snippets into disposable, independently built apps.
-module(zev_tool_guide).
-export([fixture/3, generate/6, sample/2, copy_samples/3, expression/2, paths/1,
    runtime/4, serving/5]).

fixture(Root, Work, Name) ->
    zev_tool_registry:fixture(Root, Work, false, zev_tool_git:environment(Name)).

generate(Root, Work, Name, Dependencies, Applications, Env) ->
    zev_tool_distribution:run([zev_tool_registry:source(Root, Env, "bin/zev"), "new", Name], Work, Env, 180000),
    App = filename:join(Work, Name),
    ok = zev_tool_files:replace(filename:join(App, "rebar.config"), <<"{deps, [">>,
        ["{deps, [\n", string:trim(Dependencies), ","]),
    ok = zev_tool_files:replace(filename:join([App, "src", Name ++ ".app.src"]),
        <<"[kernel, stdlib, zev]">>, Applications), App.

sample(Root, Name) -> zev_tool_files:read(filename:join(Root, "docs/site/priv/docs/snippets/" ++ Name ++ ".txt")).
copy_samples(Root, App, Pairs) ->
    [begin
        ok = zev_tool_files:write(filename:join(App, Path), sample(Root, Name)),
        %% Two displayed examples can replace the same module within one mtime
        %% second. Discard its compiled output so Rebar cannot reuse the old one.
        case filename:extension(Path) of
            ".erl" ->
                Beam = filename:basename(Path, ".erl") ++ ".beam",
                [ok = file:delete(P) || P <- filelib:wildcard(filename:join(
                    [App, "_build", "*", "lib", filename:basename(App), "ebin", Beam]))];
            _ -> ok
        end
    end || {Name, Path} <- Pairs], ok.
expression(Root, Name) ->
    Text = string:trim(sample(Root, Name)),
    Size = byte_size(Text) - 1, <<Expression:Size/binary, ".">> = Text, Expression.
paths(App) -> lists:sort(filelib:wildcard(filename:join(App, "_build/default/lib/**/ebin"))).
runtime(App, Expression, Env, Port) ->
    zev_tool_process:start(["erl", "-noshell", "-pa" | paths(App)] ++ ["-eval", Expression],
        #{cwd => App, env => [{"PORT", integer_to_list(Port)} | Env]}).
serving(Server, Client, Base, Path, Text) -> zev_tool_process:until(Server,
    fun(_) -> binary:match(zev_tool_http:get(Client, Base ++ Path), Text) =/= nomatch end, 90000).
