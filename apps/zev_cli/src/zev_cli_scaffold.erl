-module(zev_cli_scaffold).
-moduledoc false.
-compile(warn_missing_doc).
-export([new/3, new/4, page/5, app_name/1, existing_app_name/1,
         page_name/1, route_path/1, template/3, create/2, register/5,
         check_routes/3, content_paths/1, register_resource/7, extend_resource_database/3, test_path/1,
         scan_module/1, module_function/3, module_attributes/2]).

new(Bundle, Parent, Name) ->
    new(Bundle, Parent, Name, false).

new(Bundle, Parent, Name, Minimal) ->
    app_name(Name),
    {Starter, PageFiles, Fallback} = case Minimal of
        true ->
            {[{"src/" ++ Name ++ ".erl", "minimal.erl.tpl"},
              {"priv/views/home.mustache", "page.mustache.tpl"},
              {"priv/views/404.mustache", "404.mustache.tpl"},
              {"test/" ++ Name ++ "_tests.erl", "minimal_tests.erl.tpl"},
              {"README.md", "minimal.md.tpl"}],
             [], "{{^data.title}}" ++ Name ++ "{{/data.title}}"};
        false ->
            {[{"Dockerfile", "Dockerfile.tpl"},
              {".dockerignore", ".dockerignore.tpl"},
              {"src/" ++ Name ++ ".erl", "app.erl.tpl"},
              {"README.md", "README.md.tpl"}],
             page_files(Bundle, Name, "home", "/", "Welcome to " ++ Name, true, false), ""}
    end,
    Vars = [{"APP", Name}, {"TITLE_FALLBACK", Fallback}],
    Files = [
        {"config/vm.args", "vm.args.tpl"},
        {"config/cookie.sh", "cookie.sh.tpl"},
        {"src/" ++ Name ++ ".app.src", "app.src.tpl"},
        {"priv/views/layouts/site.mustache", "layout.mustache.tpl"},
        {"priv/static/site.css", "site.css.tpl"}
    ] ++ Starter,
    AppFiles = [create("rebar.config", [template(Bundle, "rebar.config.tpl", Vars),
        template(Bundle, "registry.config.tpl", [])]) |
        [create(Path, template(Bundle, Tpl, Vars)) || {Path, Tpl} <- Files]],
    Plan = [create(".zev", [Name, "\n"]),
        create(".gitignore", "_build/\n_checkouts/\n.rebar3/\nerl_crash.dump\n*.beam\n.env\n.env.*\n!.env.example\n"),
        {create, "bin/zev", zev_cli_files:read(filename:join(Bundle, "priv/bin/zev")), 8#755},
        create("bin/zev.escript", zev_cli_files:read(filename:join(Bundle, "priv/bin/zev.escript")))] ++
        AppFiles ++ PageFiles,
    {filename:join(Parent, Name), Plan}.

page(Bundle, Root, App, Name, Options) ->
    existing_app_name(App),
    page_name(Name),
    Path = maps:get(path, Options, "/" ++ Name),
    route_path(Path),
    Module = page_module(App, Name),
    Register = not maps:get(no_route, Options, false),
    Script = maps:get(script, Options, false),
    {Route, Files} = case maps:get(template_only, Options, false) of
        true when Script ->
            fail("--template-only cannot be combined with --script. Use an ordinary page module for request-dependent asset URLs.");
        true ->
            FixedRoute = iolist_to_binary(["{get, <<\"", Path, "\">>, zev_view:page(<<\"", Name,
                "\">>, #{data => #{title => <<\"", Name, "\">>}})}"]),
            {FixedRoute, fixed_page_files(Bundle, App, Name, Path, Module, Register, FixedRoute)};
        false ->
            {iolist_to_binary(["{get, <<\"", Path, "\">>, zev_view:page(", Module, ")}"]),
                page_files(Bundle, App, Name, Path, Name, Register, Script)}
    end,
    Plan = register(Root, App, Files, [{"GET", Path, Route}], Register),
    {Plan, Route}.

%% Compose all declarations into one final replacement of the application file.
register(_, _, Files, _, false) -> Files;
register(Root, App, Files, Routes, true) ->
    Source = "src/" ++ App ++ ".erl",
    Old = zev_cli_files:read(filename:join(Root, Source)),
    New = insert_routes(Root, Old, Routes),
    Files ++ [{replace, Source, Old, New}].

%% Compose routes, offline maintenance and supervision into one atomic edit.
register_resource(Root, App, Files, {Routes, Page}, RegisterRoutes, Database, RegisterDatabase) ->
    Source = "src/" ++ App ++ ".erl",
    Old = zev_cli_files:read(filename:join(Root, Source)),
    Routed = case RegisterRoutes of
        true -> insert_resource_routes(Root, Old, Routes, Page, Database);
        false -> Old
    end,
    New = case RegisterDatabase of
        true -> ensure_database(Routed, Database);
        false -> Routed
    end,
    case New =:= Old of
        true -> Files;
        false -> Files ++ [{replace, Source, Old, New}]
    end.

%% Extend a literal list of modules without evaluating application code.
extend_resource_database(Root, Path, Model) ->
    Old = zev_cli_files:read(filename:join(Root, Path)),
    try
        Chars = unicode:characters_to_list(Old),
        {ok, _, {Forms, _} = Module} = scan_module(Chars),
        [DbModule] = [M || {attribute, _, module, M} <- Forms],
        true = atom_to_list(DbModule) ++ ".erl" =:= filename:basename(Path),
        [] = [{models, 0}, {options, 0}, {assign, 2}] -- exports(Forms),
        {map, _, Fields} = callback(options, Module),
        [{call, _, {atom, _, models}, []}] =
            [V || {map_field_assoc, _, {atom, _, models}, V} <- Fields],
        List = callback(models, Module),
        Models = erl_parse:normalise(List),
        true = lists:all(fun is_atom/1, Models),
        false = lists:member(list_to_atom(Model), Models),
        New = insert_declarations(Old, Chars, List, [Model]),
        {replace, Path, Old, New}
    catch _:_ ->
        fail(["Cannot safely extend ", Path, ". Add ", Model,
            " to models/0, retain options/0 and assign/2, and rerun with --manual-database."])
    end.

%% Setup and the supervised pool must use the same options. Require manual
%% wiring if the app already has its own database or supervision policy.
ensure_database(Source, Database) ->
    try
        Chars = unicode:characters_to_list(Source),
        {ok, _, {Forms, _} = Module} = scan_module(Chars),
        {ok, Imports} = module_attributes(import, Module),
        Required = [{database, 0}, {children, 0}],
        Required = Required -- lists:append([Fs || {_, Fs} <- Imports]),
        case {callback(database, Module), callback(children, Module)} of
            {missing, missing} ->
                %% Adding both needs every import and export declaration in view.
                {ok, Exports} = module_attributes(export, Module),
                Required = Required -- lists:append(Exports),
                add_database(Chars, Database, Forms);
            {{tuple, _, [{atom, _, zev_store}, Options]}, Children} ->
                [] = Required -- exports(Forms),
                Db = list_to_atom(Database),
                true = db_options(Db, Options),
                [_] = [C || C <- list_items(Children), pool_child(Db, C)],
                Source
        end
    catch _:_ -> database_edit_error() end.

exports(Forms) -> lists:append([Fs || {attribute, _, export, Fs} <- Forms]).

callback(Name, Module) ->
    case module_function(Name, 0, Module) of
        missing -> missing;
        {ok, {function, _, Name, 0, [{clause, _, [], [], [Body]}]}} -> Body
    end.

pool_child(Db, {call, _, {remote, _, {atom, _, zev_pool}, {atom, _, child_spec}},
        [{atom, _, Db}, Options]}) -> db_options(Db, Options);
pool_child(_, _) -> false.

db_options(Db, {call, _, {remote, _, {atom, _, Db}, {atom, _, options}}, []}) -> true;
db_options(_, _) -> false.

add_database(Chars, Database, Forms) ->
    [Anno] = [A || {attribute, A, module, _} <- Forms],
    {Line, _} = erl_anno:location(Anno),
    {Before, ModuleAndRest} = lists:split(line_offset(Chars, Line), Chars),
    {ModuleLine, [$\n | Rest]} = lists:splitwith(fun(C) -> C =/= $\n end, ModuleAndRest),
    match = re:run(ModuleLine, ~S/^-module\([^)]*\)\.\r?$/, [{capture, none}]),
    NL = case lists:last(ModuleLine) of $\r -> "\r\n"; _ -> "\n" end,
    unicode:characters_to_binary([Before, ModuleLine, "\n",
        "-export([database/0, children/0]).", NL, Rest,
        NL, "database() -> {zev_store, ", Database, ":options()}.", NL,
        NL, "children() -> [zev_pool:child_spec(", Database, ", ", Database, ":options())].", NL]).

database_edit_error() ->
    fail("Cannot safely wire database/0 and children/0. Register the model and supervise the store manually, then rerun with --manual-database.").

app_name(Name) ->
    case valid_identifier(Name) andalso length(Name) =< 64 andalso
        Name =/= "zev" andalso not lists:prefix("zev_", Name) andalso
        not lists:member(Name, ["cowboy", "cowlib", "ranch", "bbmustache"]) andalso
        code:where_is_file(Name ++ ".beam") =:= non_existing andalso
        code:where_is_file(Name ++ ".app") =:= non_existing of
        true -> ok;
        false -> fail("App names must be snake_case Erlang identifiers (max 64 characters), without OTP/framework name conflicts.")
    end.

%% Existing apps may already be loaded or belong to the framework itself.
%% Keep identifier validation, but reserve collision checks for new projects.
existing_app_name(Name) ->
    case valid_identifier(Name) andalso length(Name) =< 64 of
        true -> ok;
        false -> fail("The .zev app name must be a snake_case Erlang identifier (max 64 characters).")
    end.

%% End with \z, not $: $ also matches before a final newline, which a script
%% passes on when it does not trim another command's output.
valid_identifier(Name) ->
    case re:run(Name, ~S"^[a-z][a-z0-9_]*\z", [{capture, none}]) of
        match ->
            %% Reject Erlang keywords such as receive/end, without evaluating code.
            case erl_scan:string(Name ++ ".") of {ok, [{atom, _, _}, {dot, _}], _} -> true; _ -> false end;
        nomatch -> false
    end.

page_name(Name) ->
    case length(Name) =< 128 andalso
        lists:all(fun valid_identifier/1, string:split(Name, "/", all)) of
        true -> ok;
        false -> fail("Page names use snake_case segments, e.g. members/show (max 128 characters).")
    end.

route_path("/") -> ok;
route_path([$/ | Tail] = Path) ->
    Parts = string:split(Tail, "/", all),
    Params = [P || [$: | P] <- Parts],
    Valid = lists:all(fun
        ([$: | P]) -> valid_identifier(P);
        (P) -> P =/= "." andalso P =/= ".." andalso
            re:run(P, ~S"^[a-zA-Z0-9_.-]+\z", [{capture, none}]) =:= match
    end, Parts),
    case Valid andalso length(Path) =< 1024 andalso length(Params) =:= length(lists:usort(Params)) of
        true -> ok;
        false -> fail("Use an absolute route such as /members/:id, with unique named parameters and no empty/dot segments.")
    end;
route_path(_) -> fail("--path must start with /.").

%% Inspect only literal lists, generated page contributions, concatenation and
%% groups. No application callback is evaluated while planning a change.
insert_resource_routes(Root, Source, Routes, Page, Database) ->
    Chars = unicode:characters_to_list(Source),
    {Tokens, Module} = app_module(Chars),
    Expr = case app_function(routes, Module) of
        {function, _, routes, 0, [{clause, _, [], [], [Body]}]} -> Body;
        _ -> route_edit_error()
    end,
    {Existing, Groups} = inspect_resource_routes(Expr, Root),
    check_route_collisions(Existing ++ content_routes(Module), Routes),
    Contribution = [Page, ":routes()"],
    {Position, Addition} = case Groups of
        [] -> {expression_end(Tokens, element(2, Expr), dot),
            [" ++ zev_web:group([zev:browser(), fun ", Database, ":assign/2], ", Contribution, ")"]};
        [{GroupAnno, Middleware}] ->
            require_resource_middleware(Middleware, Database),
            {group_end(Tokens, GroupAnno), [" ++ ", Contribution]};
        _ -> route_edit_error()
    end,
    {Line, Column} = Position,
    Offset = line_offset(Chars, Line) + Column - 1,
    {Before, After} = lists:split(Offset, Chars),
    unicode:characters_to_binary([Before, Addition, After]).

inspect_resource_routes({op, _, '++', Left, Right}, Root) ->
    {LP, LG} = inspect_resource_routes(Left, Root),
    {RP, RG} = inspect_resource_routes(Right, Root),
    {LP ++ RP, LG ++ RG};
inspect_resource_routes({call, Anno, {remote, _, {atom, _, zev_web}, {atom, _, group}}, [Middleware, Inner]}, Root) ->
    {Paths, Groups} = inspect_resource_routes(Inner, Root),
    case Groups of [] -> {Paths, [{Anno, Middleware}]}; _ -> route_edit_error() end;
inspect_resource_routes({call, _, {remote, _, {atom, _, zev_live}, {atom, _, components}}, [_, Inner]}, Root) ->
    %% The helper adds a transport POST for each GET lacking a matching POST.
    Paths = route_paths(Inner, Root),
    {lists:usort(Paths ++ [{"POST", Path} || {"GET", Path} <- Paths]), []};
inspect_resource_routes({call, _, {remote, _, {atom, _, Module}, {atom, _, routes}}, []}, Root) ->
    Name = atom_to_list(Module),
    case valid_identifier(Name) of true -> ok; false -> route_edit_error() end,
    try
        Source = zev_cli_files:read(filename:join([Root, "src", Name ++ ".erl"])),
        {ok, _, {Forms, _} = Page} = scan_module(unicode:characters_to_list(Source)),
        [Module] = [M || {attribute, _, module, M} <- Forms],
        {ok, {function, _, routes, 0, [{clause, _, [], [], [List]}]}} =
            module_function(routes, 0, Page),
        {route_paths(List, Root), []}
    catch _:_ -> route_edit_error() end;
inspect_resource_routes(List, Root) -> {route_paths(List, Root), []}.

require_resource_middleware(Middleware, Database) ->
    Items = list_items(Middleware),
    Browser = lists:any(fun({call, _, {remote, _, {atom, _, zev}, {atom, _, browser}}, []}) -> true;
        (_) -> false end, Items),
    Db = list_to_atom(Database),
    Assign = lists:any(fun({'fun', _, {function, {atom, _, D}, {atom, _, assign}, {integer, _, 2}}}) when D =:= Db -> true;
        (_) -> false end, Items),
    case Browser andalso Assign of
        true -> ok;
        false -> fail(["The route group must already supply zev:browser() and fun ", Database,
            ":assign/2. Use --no-route and place the printed contribution within your access policy."])
    end.

list_items({nil, _}) -> [];
list_items({cons, _, Item, Tail}) -> [Item | list_items(Tail)];
list_items(_) -> route_edit_error().

expression_end(Tokens, Anno, Kind) ->
    Start = erl_anno:location(Anno),
    case [erl_anno:location(element(2, T)) || T <- Tokens,
            element(1, T) =:= Kind, erl_anno:location(element(2, T)) >= Start] of
        [Pos | _] -> Pos;
        _ -> route_edit_error()
    end.

group_end(Tokens, Anno) ->
    Start = erl_anno:location(Anno),
    group_end_tokens([T || T <- Tokens, erl_anno:location(element(2, T)) >= Start], 0, false).
group_end_tokens([{'(', _} | Rest], Depth, _) -> group_end_tokens(Rest, Depth + 1, true);
group_end_tokens([{')', Anno} | _], 1, true) -> erl_anno:location(Anno);
group_end_tokens([{')', _} | Rest], Depth, true) -> group_end_tokens(Rest, Depth - 1, true);
group_end_tokens([_ | Rest], Depth, Seen) -> group_end_tokens(Rest, Depth, Seen);
group_end_tokens(_, _, _) -> route_edit_error().

insert_routes(_, Source, []) -> Source;
insert_routes(Root, Source, Routes) ->
    %% Parse without evaluating application code. Locations let us change only the
    %% list opening, preserving the user's comments, whitespace, and other functions.
    Chars = unicode:characters_to_list(Source),
    {Tokens, Module} = app_module(Chars),
    List = case app_function(routes, Module) of
        {function, _, routes, 0, [{clause, _, [], [], Bodies}]} -> lists:last(Bodies);
        _ -> route_edit_error()
    end,
    {Existing, Groups} = inspect_resource_routes(List, Root),
    %% Check the existing source once, before inserting any declarations. New
    %% helpers are still pending files; their supplied paths are already known.
    Destination = case public_route_lists(List) of
        [Public0] -> {list, Public0};
        [] when Groups =:= [] -> append;
        _ -> route_edit_error()
    end,
    {Paths, Edit} = route_edit(Destination, Routes),
    check_route_collisions(Existing ++ content_routes(Module), Paths),
    case Edit of
        {insert, Public, Items} -> insert_declarations(Source, Chars, Public, Items);
        {append, Contribution} ->
            {Line0, Column0} = expression_end(Tokens, element(2, List), dot),
            Offset0 = line_offset(Chars, Line0) + Column0 - 1,
            {Before0, After0} = lists:split(Offset0, Chars),
            unicode:characters_to_binary([Before0, " ++ ", Contribution, After0])
    end.

%% A component contributes a list of routes. Keep its middleware scoped to
%% the generated host instead of wrapping any existing application routes.
route_edit(_, {components, Path, Call}) ->
    {[{"GET", Path, Call}, {"POST", Path, Call}], {append, Call}};
route_edit({list, Public}, Routes) ->
    {Routes, {insert, Public, [R || {_, _, R} <- Routes]}};
route_edit(append, Routes) ->
    {Routes, {append, ["[", lists:join(", ", [R || {_, _, R} <- Routes]), "]"]}}.

%% Ordinary pages belong in the app's explicit public route list. Never enter
%% a group to choose their access policy, or append outside a group-only app.
public_route_lists({op, _, '++', Left, Right}) ->
    public_route_lists(Left) ++ public_route_lists(Right);
public_route_lists({cons, _, _, _} = List) -> [List];
public_route_lists({nil, _} = List) -> [List];
public_route_lists(_) -> [].

check_route_collisions(Existing, Routes) ->
    lists:foldl(fun({Method, Path, _}, Seen) ->
        case lists:any(fun({M, P}) -> M =:= Method andalso shape(P) =:= shape(Path) end, Seen) of
            true -> fail(["A ", Method, " route with this path shape already exists. Choose another --path."]);
            false -> [{Method, Path} | Seen]
        end
    end, Existing, Routes).

insert_declarations(Source, Chars, List, Declarations) ->
    {Line, Column} = erl_anno:location(element(2, List)),
    Offset = line_offset(Chars, Line) + Column - 1,
    {Before, [$[ | After]} = lists:split(Offset, Chars),
    Empty = element(1, List) =:= nil,
    Comma = case Empty of true -> ""; false -> "," end,
    Whitespace = lists:takewhile(fun(C) -> lists:member(C, " \t\r\n") end, After),
    Insertion = case lists:member($\n, Whitespace) of
        true ->
            Newline = case binary:match(Source, <<"\r\n">>) of nomatch -> "\n"; _ -> "\r\n" end,
            [Newline, "        ", lists:join([",", Newline, "        "], Declarations), Comma];
        false -> [lists:join(", ", Declarations), Comma, case Empty of true -> ""; false -> " " end]
    end,
    unicode:characters_to_binary([Before, "[", Insertion, After]).

app_module(Chars) ->
    case scan_module(Chars) of
        {ok, Tokens, Module} -> {Tokens, Module};
        error -> route_edit_error()
    end.

%% Route edits read routes/0, and config/0 for its content collections.
app_function(Name, Module) ->
    case module_function(Name, 0, Module) of
        {ok, Function} -> Function;
        missing -> missing;
        {error, Why} ->
            fail(["Cannot safely add a route: ", Why, ". Generators read routes/0 and config/0 "
                "exactly as written: they do not expand macros or choose between -ifdef branches. "
                "Macros and -ifdef are fine everywhere else in the module. Define each of those two "
                "functions once, without macros and outside -ifdef, or use --no-route where supported "
                "and add the route yourself."])
    end.

%% Generators edit a few named functions and never run the preprocessor, which
%% would need include paths and would pick one -ifdef branch. Keep the forms
%% outside conditional compilation that parse as written. For every other form,
%% record what it may define and why it was not read, so that a lookup refuses
%% only when its own target is affected.
-doc false.
scan_module(Chars) when is_list(Chars) ->
    case erl_scan:string(Chars, {1, 1}) of
        {ok, Tokens, _} ->
            case split_forms(Tokens, [], [], [], []) of
                error -> error;
                Module -> {ok, Tokens, Module}
            end;
        _ -> error
    end;
scan_module(_) -> error.

split_forms([], [], [], Forms, Unread) -> {lists:reverse(Forms), lists:reverse(Unread)};
split_forms([{dot, _} = Dot | Rest], Current, Open, Forms, Unread) ->
    [First | _] = Form = lists:reverse([Dot | Current]),
    Line = erl_anno:line(element(2, First)),
    case {directive(Form), Open} of
        {{open, Name}, _} -> split_forms(Rest, [], [{conditional, Name, Line} | Open], Forms, Unread);
        {branch, [_ | _]} -> split_forms(Rest, [], Open, Forms, Unread);
        {close, [_ | Outer]} -> split_forms(Rest, [], Outer, Forms, Unread);
        {form, []} ->
            case erl_parse:parse_form(Form) of
                {ok, Parsed} -> split_forms(Rest, [], Open, [Parsed | Forms], Unread);
                _ -> split_forms(Rest, [], Open, Forms, [{defines(Form), unread(Form, Line)} | Unread])
            end;
        {form, [Region | _]} ->
            %% A conditional declaration still counts where one must be absent.
            What = case erl_parse:parse_form(Form) of
                {ok, {attribute, _, Name, Value}} -> {attribute, Name, Value};
                _ -> defines(Form)
            end,
            split_forms(Rest, [], Open, Forms, [{What, Region} | Unread]);
        _ -> error
    end;
split_forms([Token | Rest], Current, Open, Forms, Unread) ->
    split_forms(Rest, [Token | Current], Open, Forms, Unread);
split_forms(_, _, _, _, _) -> error.

directive([{'-', _}, {atom, _, Name} | _]) when Name =:= ifdef; Name =:= ifndef -> {open, Name};
directive([{'-', _}, {'if', _} | _]) -> {open, 'if'};
directive([{'-', _}, {'else', _} | _]) -> branch;
directive([{'-', _}, {atom, _, elif} | _]) -> branch;
directive([{'-', _}, {atom, _, endif} | _]) -> close;
directive(_) -> form.

%% The head is enough to tell a zero-argument function from the others.
defines([{atom, _, Name}, {'(', _}, {')', _} | _]) -> {function, Name, true};
defines([{atom, _, Name}, {'(', _} | _]) -> {function, Name, false};
defines([{'-', _}, {atom, _, Name} | _]) -> {attribute, Name};
defines([First | _]) -> {unknown, erl_anno:line(element(2, First))}.

unread([{'?', Anno}, {Type, _, Name} | _], _) when Type =:= atom; Type =:= var ->
    {macro, Name, erl_anno:line(Anno)};
unread([_ | Rest], Line) -> unread(Rest, Line);
unread([], Line) -> {syntax, Line}.

%% One definition that can be edited as written, `missing`, or the reason the
%% module may define the function somewhere the generator did not read.
-doc false.
module_function(Name, Arity, {Forms, Unread}) ->
    Label = io_lib:format("~ts/~b", [Name, Arity]),
    Found = [F || {function, _, N, A, _} = F <- Forms, N =:= Name, A =:= Arity],
    Hidden = [hidden(Label, What, Why) || {What, Why} <- Unread,
        case What of
            {function, Name, Nullary} -> Nullary =:= (Arity =:= 0);
            %% A form that starts with a macro could be the only definition.
            {unknown, _} -> Found =:= [];
            _ -> false
        end],
    case {Found, Hidden} of
        {[], []} -> missing;
        {[Function], []} -> {ok, Function};
        {_, []} -> {error, [Label, " is defined more than once"]};
        {_, [Why | _]} -> {error, Why}
    end.

hidden(Label, {unknown, Line}, _) ->
    io_lib:format("line ~b cannot be read without the preprocessor and may define ~ts", [Line, Label]);
hidden(Label, _, {conditional, Name, Line}) ->
    io_lib:format("~ts is defined inside the -~s block that starts on line ~b", [Label, Name, Line]);
hidden(Label, _, {macro, Name, Line}) ->
    io_lib:format("~ts uses the macro ?~ts on line ~b", [Label, Name, Line]);
hidden(Label, _, {syntax, Line}) ->
    io_lib:format("~ts, which starts on line ~b, has a syntax error", [Label, Line]).

%% Every value the module may declare for an attribute, including those under
%% conditional compilation, or `unread` when one of them could not be read.
-doc false.
module_attributes(Name, {Forms, Unread}) ->
    case [What || {What, _} <- Unread, What =:= {attribute, Name} orelse element(1, What) =:= unknown] of
        [] ->
            {ok, [Value || {attribute, _, N, Value} <- Forms, N =:= Name] ++
                [Value || {{attribute, N, Value}, _} <- Unread, N =:= Name]};
        _ -> unread
    end.

%% Only a direct, proper list is safe to extend automatically. Computed lists,
%% macros inside routes/0, and multiple clauses remain supported through --no-route.
route_paths(List, Root) ->
    try [route_key(Item, Root) || Item <- list_items(List)]
    catch _:_ -> route_edit_error() end.

%% Only method and path determine a collision. Leave handlers, middleware
%% and template data opaque, even when their expressions contain calls.
route_key({call, _, {remote, _, {atom, _, zev}, {atom, _, get}}, [Path | Args]}, Root)
        when length(Args) =:= 1; length(Args) =:= 2 ->
    {"GET", binary_to_list(route_declaration(Path, Root))};
route_key({call, _, {remote, _, {atom, _, zev}, {atom, _, post}}, [Path, _Handler]}, Root) ->
    {"POST", binary_to_list(route_declaration(Path, Root))};
route_key({tuple, _, [Method, Path | Args]}, Root)
        when length(Args) =:= 1; length(Args) =:= 2 ->
    Verb = case erl_parse:normalise(Method) of
        M when is_atom(M) -> string:uppercase(atom_to_list(M));
        M when is_binary(M) -> binary_to_list(M)
    end,
    {Verb, binary_to_list(route_declaration(Path, Root))}.

route_declaration({call, _, {remote, _, {atom, _, Module}, {atom, _, pattern}},
        [{atom, _, Action}]}, Root) ->
    %% These are ordinary generated application modules, read as source. Keep
    %% module names within src/ and require the declaration to match its file.
    Name = atom_to_list(Module),
    case valid_identifier(Name) of true -> ok; false -> route_edit_error() end,
    Source = zev_cli_files:read(filename:join([Root, "src", Name ++ ".erl"])),
    {ok, _, {Forms, _} = Helper} = scan_module(unicode:characters_to_list(Source)),
    [Module] = [M || {attribute, _, module, M} <- Forms],
    {ok, {function, _, collection, 0, [{clause, _, [], [], [Collection]}]}} =
        module_function(collection, 0, Helper),
    Base = erl_parse:normalise(Collection),
    true = is_binary(Base),
    route_path(binary_to_list(Base)),
    false = lists:member($:, binary_to_list(Base)),
    {ok, {function, _, pattern, 1, Clauses}} = module_function(pattern, 1, Helper),
    Patterns = [case Clause of
        {clause, _, [{atom, _, A}], [], [Body]} -> {A, Body};
        _ -> route_edit_error()
    end || Clause <- Clauses],
    Actions = [A || {A, _} <- Patterns],
    true = length(Actions) =:= length(lists:usort(Actions)),
    {Action, Body} = lists:keyfind(Action, 1, Patterns),
    helper_declaration(Body, Base);
route_declaration(Path, _) -> erl_parse:normalise(Path).

helper_declaration({call, _, {atom, _, collection}, []}, Base) -> Base;
helper_declaration({call, _, {remote, _, {atom, _, zev_router}, {atom, _, prefix}},
        [{call, _, {atom, _, collection}, []}, Suffix]}, Base) ->
    Tail = erl_parse:normalise(Suffix),
    true = is_binary(Tail),
    %% Match prefix/2's root normalization without requiring zev_router at CLI
    %% runtime. Restrict both literals to the CLI's inspectable path syntax.
    route_path(binary_to_list(Tail)),
    Prefix = case Base of <<"/">> -> <<>>; _ -> Base end,
    Path = <<Prefix/binary, Tail/binary>>,
    route_path(binary_to_list(Path)),
    Path;
helper_declaration(_, _) -> route_edit_error().

line_offset(_, 1) -> 0;
line_offset(Chars, Line) ->
    {Before, [$\n | After]} = lists:splitwith(fun(C) -> C =/= $\n end, Chars),
    length(Before) + 1 + line_offset(After, Line - 1).

route_edit_error() ->
    fail("Cannot safely add a route. Use a proper list of route tuples with literal methods, zev:get/2,3 or zev:post/2. "
        "Use literal paths or inspectable resource pattern/1 helpers. "
        "Ambiguous groups or other computed routes need manual registration; use --no-route where supported. "
        "For a blog, configure content manually instead of using the generator.").

shape(Path) -> [case P of [$: | _] -> ":"; _ -> P end || P <- string:split(Path, "/", all)].
page_module(App, Name) -> App ++ "_" ++ lists:flatten(lists:join("_", string:split(Name, "/", all))) ++ "_page".

fixed_page_files(Bundle, App, Name, Path, Module, Register, Route) ->
    Test = case Register of
        true -> "page_tests.erl.tpl";
        false -> "fixed_page_unit_tests.erl.tpl"
    end,
    Vars = [{"APP", App}, {"MODULE", Module}, {"TITLE", Name},
        {"PATH", test_path(Path)}, {"ROUTE", binary_to_list(Route)}, {"SCRIPT_ASSERTION", ""}],
    [create("priv/views/" ++ Name ++ ".mustache", template(Bundle, "page.mustache.tpl", Vars)),
        create("test/" ++ Module ++ "_tests.erl", template(Bundle, Test, Vars))].

page_files(Bundle, App, Name, Path, Title, Register, Script) ->
    Module = page_module(App, Name),
    TestPath = test_path(Path),
    ScriptOptions = case Script of
        true -> ", #{scripts => [zev_assets:url(Ctx, ~\"pages/" ++ Name ++ ".js\")]}";
        false -> ""
    end,
    ScriptAssertion = case Script of
        true -> ",\n    #{static := #{prefix := Prefix}} = zev:config(" ++ App ++ "),\n"
            "    ScriptUrl = <<Prefix/binary, \"/pages/" ++ Name ++ ".js\">>,\n"
            "    ScriptTag = [~\"<script type=\\\"module\\\" src=\\\"\", zev_view:escape(ScriptUrl), "
            "~\"\\\"></script>\"],\n"
            "    ?assertNotEqual(nomatch, binary:match(Body, iolist_to_binary(ScriptTag))),\n"
            "    ScriptResponse = zev_web:handle(App, zev_web:request(get, ScriptUrl)),\n"
            "    ?assertMatch(#{status := 200}, ScriptResponse)";
        false -> ""
    end,
    Vars = [{"APP", App}, {"MODULE", Module}, {"TEMPLATE", Name}, {"TITLE", Title},
        {"PATH", TestPath}, {"SCRIPT_OPTIONS", ScriptOptions}, {"SCRIPT_ASSERTION", ScriptAssertion}],
    Test = case Register of true -> "page_tests.erl.tpl"; false -> "page_unit_tests.erl.tpl" end,
    PageTemplate = case Script of true -> "page_script.mustache.tpl"; false -> "page.mustache.tpl" end,
    Files = [create("src/" ++ Module ++ ".erl", template(Bundle, "page.erl.tpl", Vars)),
        create("priv/views/" ++ Name ++ ".mustache", template(Bundle, PageTemplate, Vars)),
        create("test/" ++ Module ++ "_tests.erl", template(Bundle, Test, Vars))],
    case Script of
        true -> Files ++ [create("priv/static/pages/" ++ Name ++ ".js", template(Bundle, "page.js.tpl", Vars))];
        false -> Files
    end.

test_path(Path) ->
    lists:flatten(lists:join("/", [case P of [$: | _] -> "example"; _ -> P end || P <- string:split(Path, "/", all)])).

template(Bundle, Name, Vars) ->
    Data = zev_cli_files:read(filename:join([Bundle, "priv/templates", Name])),
    lists:foldl(fun({Key, Value}, Acc) ->
        binary:replace(Acc, list_to_binary("@@" ++ Key ++ "@@"), list_to_binary(Value), [global])
    end, Data, Vars).

create(Path, Data) -> {create, Path, iolist_to_binary(Data), 8#644}.
fail(Message) -> throw({cli_error, Message}).

-doc false.
check_routes(Root, App, Routes) ->
    _ = insert_routes(Root, zev_cli_files:read(filename:join([Root, "src", App ++ ".erl"])), Routes),
    ok.

%% Shorthand content collections contribute routes without explicit tuples.
%% Read only literal declarations so later generators cannot shadow their URLs.
content_routes(Module) ->
    case app_function(config, Module) of
        {function, _, config, 0, [{clause, _, [], [], Body}]} ->
            case lists:last(Body) of
                {map, _, Fields} ->
                    Settings = [case Field of
                        {map_field_assoc, _, {atom, _, Key}, Value} -> {Key, Value};
                        _ -> route_edit_error()
                    end || Field <- Fields],
                    case [V || {content, V} <- Settings] of
                        [] -> [];
                        [{map, _, Collections}] ->
                            Entries = [case Field of
                                {map_field_assoc, _, {atom, _, Alias}, Value} -> {Alias, Value};
                                _ -> route_edit_error()
                            end || Field <- Collections],
                            Names = [Alias || {Alias, _} <- Entries],
                            case length(Names) =:= length(lists:usort(Names)) of
                                true -> lists:append([content_collection_routes(V) || {_, V} <- Entries]);
                                false -> route_edit_error()
                            end;
                        _ -> route_edit_error()
                    end;
                _ -> []
            end;
        _ -> []
    end.

content_collection_routes(Node) ->
    try erl_parse:normalise(Node) of
        #{path := Path} = Config when is_binary(Path) ->
            Paths = content_paths(Path),
            Articles = [{"GET", P} || P <- Paths],
            case maps:is_key(index, Config) of
                true ->
                    Parts = binary:split(string:trim(Path, trailing, "/"), <<"/">>, [global]),
                    Index0 = iolist_to_binary(lists:join(<<"/">>, lists:droplast(Parts))),
                    Index = case Index0 of <<>> -> <<"/">>; _ -> Index0 end,
                    [{"GET", binary_to_list(Index)} | Articles];
                false -> Articles
            end;
        _ -> route_edit_error()
    catch _:_ -> route_edit_error() end.

%% Mirror the three literal declarations made by zev_content:routes/2 without
%% loading optional packages into the CLI. Capture names do not affect shape.
-doc false.
content_paths(Path) when is_binary(Path) ->
    Base = binary_to_list(string:trim(Path, trailing, "/")),
    route_path(Base),
    Parts = string:split(Base, "/", all),
    case {lists:last(Parts), [P || [$: | _] = P <- Parts]} of
        {[$: | Name], [_]} when Name =/= [] ->
            Asset = case Name of "asset" -> "asset_"; _ -> "asset" end,
            [Base, Base ++ "/", Base ++ "/:" ++ Asset];
        _ -> route_edit_error()
    end;
content_paths(_) -> route_edit_error().
