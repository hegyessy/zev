%% Optional maintenance entry point. No database is opened during normal startup.
-module(zev_db).
-moduledoc false.
-compile(warn_missing_doc).
-export([cli/3, run/3]).

cli(App, Action, Options) ->
    halt(run(App, Action, Options)).

run(App, Action, Options) ->
    try
        {module, App} = code:ensure_loaded(App),
        _ = application:load(App),
        case erlang:function_exported(App, database, 0) of
            true -> ok;
            false -> fail("Add database/0 to your app to configure database commands.")
        end,
        {Adapter, Config} = App:database(),
        {module, Adapter} = code:ensure_loaded(Adapter),
        case erlang:function_exported(Adapter, maintenance, 3) of
            true -> ok;
            false -> fail("This database adapter does not support maintenance commands.")
        end,
        ok = Adapter:maintenance(Action, Config, Options),
        0
    catch
        throw:{database_error, Message} ->
            io:format(standard_error, "zev db: ~ts~n", [Message]), 1;
        _:_ ->
            %% Callback exceptions can include credentials or saved records.
            io:put_chars(standard_error,
                "zev db: Operation failed. No automatic retry was attempted. Check the database configuration and recovery guide.\n"), 1
    end.

fail(Message) -> throw({database_error, Message}).
