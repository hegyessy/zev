%% Generators build plans; the shared writer owns collision checks and rollback.
-module(zev_cli_generate).
-moduledoc false.
-compile(warn_missing_doc).
-export([plan/6]).

plan(Kind, Bundle, Root, App, Name, Options) ->
    zev_cli_scaffold:existing_app_name(App),
    zev_cli_scaffold:page_name(Name),
    generate(Kind, Bundle, Root, App, Name, Options).

generate("blog", Bundle, Root, App, Name, Options) ->
    blog(Bundle, Root, App, Name, Options);
generate("template", _, _, _, Name, _) ->
    {[zev_cli_scaffold:create("priv/views/" ++ Name ++ ".mustache",
        """
        <section>
          <h2>{{data.title}}</h2>
        </section>

        """)], []};
generate("live", Bundle, Root, App, Name, Options) ->
    Module = module(App, Name, "_live"),
    Vars = [{"MODULE", Module}],
    Files = [file(Bundle, "live.erl.tpl", "src/" ++ Module ++ ".erl", Vars),
        file(Bundle, "live_tests.erl.tpl", "test/" ++ Module ++ "_tests.erl", Vars)],
    {Base, Mount} = case maps:find(path, Options) of
        error ->
            {Files, ["Wrap the host routes in zev_live:components(", Module, ", Routes) with zev:browser() middleware.\n",
                "Place {{{live}}} in Mustache or zev_live:component(Ctx) in Erlang. Load zev-live.js once.\n",
                "https://hegyessy.github.io/zev-docs/docs/live-components/\n"]};
        {ok, Path} ->
            zev_cli_scaffold:route_path(Path),
            case lists:member($:, Path) of
                true -> fail("Live --path must be a literal path, e.g. /greeting.");
                false -> ok
            end,
            Registered = not maps:get(no_route, Options, false),
            Host = file(Bundle, "live.mustache.tpl", "priv/views/" ++ Name ++ ".mustache", []),
            Call = string:trim(zev_cli_scaffold:template(Bundle, "live_routes.erl.tpl",
                [{"PATH", Path}, {"NAME", Name} | Vars])),
            Routes = {components, Path, Call},
            Instructions = case Registered of
                true -> [];
                false -> ["Append to ", App, ":routes/0 with ++\n    ", Call, "\n"]
            end,
            {zev_cli_scaffold:register(Root, App, Files ++ [Host], Routes, Registered), Instructions}
    end,
    Manual = maps:get(manual_setup, Options, false),
    Project = #{root => Root, build_root => Root, app => App, live_template => maps:is_key(path, Options)},
    {Plan, Next} = case Manual of
        true -> {Base, []};
        false -> try zev_cli_optional:plan(Project, [live], Base)
            catch throw:{cli_error, Message} ->
                fail([Message, " Use --manual-setup to configure dependencies, sessions and static assets yourself."])
            end
    end,
    Setup = case Manual of
        true -> ["Add zev_live, zev_html, zev_session and zev_csrf to dependencies and applications.\n",
            "Configure sessions and static.include with fun zev_live:assets/0.\n",
            "For a full commit pin, add zev_mustache and zev_view at the same ref in rebar.config.\n",
            "    If already locked, run rebar3 upgrade zev_mustache,zev_view.\n"];
        false -> "Live dependencies, sessions and static assets are configured. "
    end,
    {Plan, ["\n", Mount, Next, Setup,
        "Review sessions.origin, then run bin/zev build and bin/zev test.\n"]};
generate(Kind, Bundle, Root, App, Name, Options) when Kind =:= "api"; Kind =:= "channel" ->
    {Prefix, Methods} = case Kind of
        "api" -> {"/api/", [{"GET", "get"}, {"POST", "post"}]};
        "channel" -> {"/socket/", [{"GET", "handle"}]}
    end,
    Path = maps:get(path, Options, Prefix ++ Name),
    zev_cli_scaffold:route_path(Path),
    Module = module(App, Name, "_" ++ Kind),
    Vars = [{"MODULE", Module}, {"NAME", Name}],
    Files = [file(Bundle, Kind ++ ".erl.tpl", "src/" ++ Module ++ ".erl", Vars),
        file(Bundle, Kind ++ "_tests.erl.tpl", "test/" ++ Module ++ "_tests.erl", Vars)],
    Routes = [{Method, Path, iolist_to_binary(["{", string:lowercase(Method),
        ", <<\"", Path, "\">>, fun ", Module, ":", Function, "/1}"])}
        || {Method, Function} <- Methods],
    Registered = not maps:get(no_route, Options, false),
    Base = zev_cli_scaffold:register(Root, App, Files, Routes, Registered),
    Mount = route_instructions(App, [Route || {_, _, Route} <- Routes], Registered),
    case Kind of
        "api" -> {Base, [Mount, "Sample routes are public and stateless. Add guards before using private data.\n"]};
        "channel" ->
            Project = #{root => Root, build_root => Root, app => App},
            {Plan, Next} = case maps:get(manual_setup, Options, false) of
                true -> {Base, "Add zev_channels and zev_websocket to dependencies and applications.\n"};
                false -> try zev_cli_optional:plan(Project, [channels], Base)
                    catch throw:{cli_error, Message} ->
                        fail([Message, " Use --manual-setup to configure channel packages yourself."])
                    end
            end,
            {Plan, [Mount, Next, "Native joins are denied until you implement authenticate/1 and authorize/3.\n"]}
    end;
generate("route", Bundle, Root, App, Name, Options) ->
    Path = required_path(Options),
    Method = string:uppercase(maps:get(method, Options, "GET")),
    case lists:member(Method, ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]) of
        true -> ok;
        false -> fail("Unsupported --method. Use GET, HEAD, POST, PUT, PATCH, DELETE, or OPTIONS.")
    end,
    Module = module(App, Name, "_handler"),
    Vars = [{"MODULE", Module}, {"METHOD", string:lowercase(Method)}, {"APP", App},
        {"PATH", zev_cli_scaffold:test_path(Path)}],
    Registered = not maps:get(no_route, Options, false),
    Test = case Registered of true -> "route_tests.erl.tpl"; false -> "route_unit_tests.erl.tpl" end,
    Files = [file(Bundle, "route.erl.tpl", "src/" ++ Module ++ ".erl", Vars),
        file(Bundle, Test, "test/" ++ Module ++ "_tests.erl", Vars)],
    Route = iolist_to_binary(["{", string:lowercase(Method), ", <<\"", Path,
        "\">>, fun ", Module, ":handle/1}"]),
    {zev_cli_scaffold:register(Root, App, Files, [{Method, Path, Route}], Registered),
        route_instructions(App, [Route], Registered)};
generate(Kind, Bundle, Root, App, Name, Options) when Kind =:= "model"; Kind =:= "resource" ->
    %% Generated names should be usable on either database.
    case lists:prefix("sqlite_", Name) orelse lists:prefix("pg_", Name) orelse length(Name) > 63 of
        true -> fail("Use a table name of up to 63 characters without a sqlite_ or pg_ prefix.");
        false -> ok
    end,
    zev_cli_scaffold:existing_app_name(Name),
    Fields = fields(maps:get(fields, Options)),
    Model = module(App, Name, ""),
    Vars = [{"APP", App}, {"MODEL", Model}, {"NAME", Name},
        {"SCHEMA", join([K ++ " => " ++ type(T) || {K, T} <- Fields], ",\n        ")},
        {"EXAMPLE", join([K ++ " => " ++ example(T) || {K, T} <- Fields], ", ")},
        {"FIELDS", join([K || {K, _} <- Fields], ", ")},
        {"FIRST", element(1, hd(Fields))}],
    Files = [file(Bundle, "model.erl.tpl", "src/" ++ Model ++ ".erl", Vars),
        file(Bundle, "model_tests.erl.tpl", "test/" ++ Model ++ "_tests.erl", Vars)],
    case Kind of
        "model" ->
            Guide = "docs/generated/" ++ Name ++ ".md",
            Base = Files ++ [file(Bundle, "model_setup.md.tpl", Guide, [{"VERSION", zev_cli:version()} | Vars])],
            Manual = maps:get(manual_setup, Options, false),
            {Plan, []} = case Manual of
                true -> {Base, []};
                false -> try zev_cli_optional:plan(
                    #{root => Root, build_root => Root, app => App}, [model], Base)
                catch throw:{cli_error, Message} ->
                    fail([Message, " Use --manual-setup to add zev_store manually."])
                end
            end,
            Instructions = case Manual of
                true -> "Add zev_store to rebar.config and the application's applications list manually; choose your adapter separately. ";
                false -> "zev_store dependency and runtime application are included; choose your adapter separately. "
            end,
            {Plan, ["\n", Instructions, "Model setup: ", Guide, " (model registration).\n"]};
        "resource" -> resource(Bundle, Root, App, Name, Options, Fields, Model, Files, Vars)
    end.

resource(Bundle, Root, App, Name, Options, Fields, Model, ModelFiles, Vars) ->
    Path = required_path(Options),
    case Path =/= "/" andalso not lists:member($:, Path) of
        true -> ok;
        false -> fail("Resource --path must be a non-root literal collection path, e.g. /members.")
    end,
    Search = search_fields(Options, Fields),
    Display = display_field(Options, Fields),
    Delete = maps:get(with_delete, Options, false),
    ManualDatabase = maps:get(manual_database, Options, false),
    Page = module(App, Name, "_page"),
    Paths = module(App, Name, "_paths"),
    Database = App ++ "_db",
    DatabasePath = "src/" ++ Database ++ ".erl",
    DatabaseExists = filelib:is_regular(filename:join(Root, DatabasePath)),
    case {ManualDatabase, DatabaseExists} of
        {true, false} -> fail("--manual-database requires an existing " ++ DatabasePath ++
            " that exports assign/2.");
        _ -> ok
    end,
    BaseRoutes = [{"GET", Path, index}, {"GET", Path ++ "/new", new}, {"POST", Path, create},
        {"GET", Path ++ "/:id", show}, {"GET", Path ++ "/:id/edit", edit},
        {"POST", Path ++ "/:id", update}],
    RouteSpecs = case Delete of
        true -> BaseRoutes ++ [{"POST", Path ++ "/:id/delete", delete}];
        false -> BaseRoutes
    end,
    Routes = [{Method, Url, iolist_to_binary(["{", string:lowercase(Method), ", ", Paths,
        ":pattern(", atom_to_list(resource_pattern(Action)), "), zev_view:page(", Page, ", ",
        atom_to_list(Action), ")}"])} || {Method, Url, Action} <-
        RouteSpecs],
    %% Snippet values intentionally come first: later PATH/MODEL replacements
    %% also resolve placeholders inside the optional snippets.
    Booleans = [{K, T} || {K, T} <- Fields, T =:= "boolean" orelse T =:= "nullable_boolean"],
    V0 = [{"SELECTIONS", selections(Booleans)}, {"CHOICE", choice(Booleans)},
        {"SEARCH_FORM", search_form(Search)}, {"SEARCH_QUERY", search_query(Search)},
        {"SEARCH_FIELDS", search_atoms(Search)}, {"DISPLAY_VALUE", display_value(Display)},
        {"DELETE_EXPORT", case Delete of true -> ", delete/1"; false -> "" end},
        {"DELETE_HELPER", delete_helper(Delete)},
        {"DELETE_FORM", delete_form(Delete)}, {"PAGE", Page}, {"PATHS", Paths}, {"PATH", Path},
        {"INPUTS", inputs(Fields)}, {"ROUTES", lists:join(",\n        ", [R || {_, _, R} <- Routes])}, {"DETAILS", details(Fields)},
        {"FORM_ATTRIBUTES", join([K ++ " => " ++ form_attribute(T) || {K, T} <- Fields], ", ")},
        {"FORM_VALUES", join(["<<\"" ++ K ++ "\">> => " ++ form_example(T) || {K, T} <- Fields], ", ")},
        {"VERSION", zev_cli:version()} | Vars],
    BrowserTests = case ManualDatabase of
        true -> [];
        false -> binary_to_list(zev_cli_scaffold:template(Bundle, "resource_browser_tests.erl.tpl", V0))
    end,
    V = [{"BROWSER_EXPORT", case ManualDatabase of true -> ""; false -> "-export([routes/0, config/0]).\n" end},
        {"BROWSER_TESTS", BrowserTests} | V0],
    Templates = ["index", "new", "show", "edit"],
    Guide = "docs/generated/" ++ Name ++ ".md",
    DatabaseFiles = case ManualDatabase of
        true -> [];
        false -> [{DatabasePath, "resource_database.erl.tpl"}]
    end,
    DatabaseEdits = case {ManualDatabase, DatabaseExists} of
        {false, true} -> [zev_cli_scaffold:extend_resource_database(Root, DatabasePath, Model)];
        _ -> []
    end,
    SupportFiles = DatabaseEdits ++ missing_files(Root, Bundle, V, DatabaseFiles),
    Files = ModelFiles ++ SupportFiles ++ [file(Bundle, "resource_page.erl.tpl", "src/" ++ Page ++ ".erl", V),
        file(Bundle, "resource_paths.erl.tpl", "src/" ++ Paths ++ ".erl", V),
        file(Bundle, "resource_page_tests.erl.tpl", "test/" ++ Page ++ "_tests.erl", V),
        file(Bundle, "resource_setup.md.tpl", Guide, V)] ++
        [file(Bundle, "resource_" ++ T ++ ".mustache.tpl", "priv/views/" ++ Name ++ "/" ++ T ++ ".mustache", V)
            || T <- Templates] ++ [file(Bundle, "resource_fields.mustache.tpl",
                "priv/views/" ++ Name ++ "/fields.mustache", V)],
    Registered = not maps:get(no_route, Options, false),
    DatabaseInstructions = case ManualDatabase of
        true -> ["\nDatabase wiring was preserved. Register ", Model,
            " in your backend and ensure ", Database,
            ":assign/2 supplies its store. Follow your adapter's explicit schema-change workflow.\n"];
        false -> []
    end,
    Base = zev_cli_scaffold:register_resource(Root, App, Files, {Routes, Page}, Registered, Database,
        not ManualDatabase),
    Features = case ManualDatabase of true -> [model, sessions]; false -> [model, sessions, data] end,
    ManualSetup = maps:get(manual_setup, Options, false),
    {Plan, []} = case ManualSetup of
        true -> {Base, []};
        false -> zev_cli_optional:plan(#{root => Root, build_root => Root, app => App},
            Features, Base)
    end,
    Setup = case ManualSetup of
        true -> "Next: configure the optional libraries in the generated guide, then run bin/zev build.\n";
        false -> "Next: bin/zev build\n"
    end,
    Migrate = case ManualDatabase of
        true -> "Complete your backend's setup or schema change before serving.\n";
        false -> "Stop the app, review the plan and apply it:\nbin/zev db status --offline\nbin/zev db setup --offline\n"
    end,
    {Plan,
        [resource_route_instructions(App, Page, Database, Registered),
         DatabaseInstructions,
         "\nReview the optional setup and remaining backend steps in ", Guide,
         ".\n", Setup, Migrate,
         "Then: bin/zev server\n"]}.

resource_pattern(create) -> index;
resource_pattern(update) -> show;
resource_pattern(Action) -> Action.

missing_files(Root, Bundle, Vars, Specs) ->
    [file(Bundle, Template, Path, Vars) || {Path, Template} <- Specs,
        not filelib:is_regular(filename:join(Root, Path))].

search_fields(Options, Fields) ->
    case maps:find(search, Options) of
        error -> [];
        {ok, Value} ->
            Names = string:split(Value, ",", all),
            Text = [Name || {Name, Type} <- Fields,
                Type =:= "text" orelse Type =:= "nullable_text"],
            case Names =/= [] andalso lists:all(fun(N) ->
                    N =/= "" andalso lists:member(N, Text)
                end, Names) andalso length(Names) =:= length(lists:usort(Names)) of
                true -> Names;
                false -> fail("--search accepts distinct generated text fields separated by commas.")
            end
    end.

display_field(Options, Fields) ->
    Names = ["id" | [Name || {Name, _} <- Fields]],
    case maps:find(display, Options) of
        {ok, Name} ->
            case lists:member(Name, Names) of
                true -> Name;
                false -> fail("--display must name a generated field.")
            end;
        error ->
            case [Name || {Name, Type} <- Fields,
                    Type =:= "text" orelse Type =:= "nullable_text"] of
                [Only] -> Only;
                _ -> "id"
            end
    end.

search_form([]) -> "";
search_form(_) ->
    """
    <form method="get" action="{{data.collection_url}}">
    <label for="search">Search <input id="search" name="q" value="{{data.query}}" maxlength="128"></label>
    <button type="submit">Search</button>
    </form>

    """.

search_query([]) ->
    """
    filter(Params) when map_size(Params) =:= 0 -> {ok, #{}, <<>>};
    filter(_) -> invalid.
    """;
search_query(_) ->
    """
    filter(Params) when map_size(Params) =:= 0 -> {ok, #{}, <<>>};
    filter(#{~"q" := Text} = Params) when map_size(Params) =:= 1, byte_size(Text) =< 512 ->
        case zev_model:valid(text, Text) andalso string:length(Text) =< 128 of
            true -> {ok, #{search => #{text => Text, fields => search_fields()}}, Text};
            false -> invalid
        end;
    filter(_) -> invalid.
    """.

search_atoms([]) -> "";
search_atoms(Names) -> ["search_fields() -> [", join(Names, ", "), "]."].

display_value("id") -> "label(#{id := Id}) -> integer_to_binary(Id).";
display_value(Field) ->
    ["label(#{id := Id, ", Field, " := Value}) ->\n",
     "    case Value of\n",
     "        null -> integer_to_binary(Id);\n",
     "        <<>> -> integer_to_binary(Id);\n",
     "        _ when is_boolean(Value) -> atom_to_binary(Value);\n",
     "        _ -> Value\n",
     "    end."].

selections([]) -> "";
selections(Keys) ->
    ["\n        selected => #{", join([K ++ " => choice(maps:get(" ++ K ++ ", Values), " ++
        case T of "boolean" -> "invalid"; "nullable_boolean" -> "unset" end ++ ")"
        || {K, T} <- Keys], ",\n                      "), "},"].

choice([]) -> "";
choice(_) ->
    """
    choice(~"true", _) -> #{true => true};
    choice(~"false", _) -> #{false => true};
    choice(<<>>, Blank) -> #{Blank => true};
    choice(_, _) -> #{invalid => true}.

    """.

delete_helper(false) -> "";
delete_helper(true) ->
    """
    delete(#{store := Store, state := #{form := Fields}} = Ctx) ->
        Rev = maps:get(~"revision", Fields, <<>>),
        with_row(Ctx, fun(#{'__meta__' := #{revision := Current}} = Row) ->
            %% Authorization seam: check the user's access to Row here.
            case Rev of
                <<>> -> zev_http:text(422, ~"A revision is required.");
                Current -> remove(Store, Row);
                _ -> changed()
            end
        end).

    remove(Store, Row) ->
        case zev_store:delete(Store, Row) of
            ok -> zev_http:redirect(@@PATHS@@:index());
            {error, conflict} -> changed();
            {error, _} -> unavailable()
        end.

    changed() -> zev_http:text(409, ~"This record changed. Open it again before deleting.").

    """.

delete_form(false) -> "";
delete_form(true) ->
    """
    <form method="post" action="{{data.delete_url}}">
    <input type="hidden" name="csrf" value="{{state.csrf}}">
    <input type="hidden" name="revision" value="{{data.revision}}">
    <p>Deleting cannot be undone.</p>
    <button type="submit">Delete this record</button>
    </form>

    """.

required_path(Options) ->
    case maps:find(path, Options) of
        {ok, Path} -> zev_cli_scaffold:route_path(Path), Path;
        error -> fail("Supply an explicit --path, e.g. --path /members.")
    end.

fields([]) -> fail("Supply at least one FIELD:TYPE, e.g. name:text active:boolean.");
fields(Values) ->
    Fields = [case string:split(V, ":", all) of
        [Name, Type] ->
            zev_cli_scaffold:existing_app_name(Name),
            case length(Name) > 63 orelse lists:member(Name, ["xmin","xmax","ctid","cmin","cmax","tableoid"]) of
                true -> fail("Choose a field name up to 63 characters that is not a PostgreSQL system column.");
                false -> ok
            end,
            _ = type(Type),
            {Name, Type};
        _ -> fail("Fields use FIELD:TYPE; nullable types use nullable_text, nullable_integer, or nullable_boolean.")
    end || V <- Values],
    Names = [K || {K, _} <- Fields],
    case length(Names) =:= length(lists:usort(Names)) andalso
        not lists:any(fun(K) -> lists:member(K, ["id", "revision", "csrf"]) end, Names) of
        true -> Fields;
        false -> fail("Field names must be distinct; id, revision, and csrf are reserved.")
    end.

type("text") -> "#{type => text, required => true}";
type("integer") -> "#{type => integer, required => true}";
type("boolean") -> "#{type => boolean, required => true, default => false}";
type("nullable_text") -> "text";
type("nullable_integer") -> "integer";
type("nullable_boolean") -> "boolean";
type(_) -> fail("Supported field types: text, integer, boolean, nullable_text, nullable_integer, nullable_boolean.").
example("text") -> "<<\"Example\">>";
example("integer") -> "1";
example("boolean") -> "true";
example("nullable_" ++ _) -> "null".

form_attribute("text") -> "<<\" <Draft> \">>";
form_attribute("nullable_text") -> "<<>>";
form_attribute(Type) -> example(Type).

form_example("text") -> "<<\" <Draft> \">>";
form_example("integer") -> "<<\"001\">>";
form_example("boolean") -> "<<\"true\">>";
form_example("nullable_" ++ _) -> "<<>>".

inputs(Fields) -> join([[input(K, T), field_errors(K, T)] || {K, T} <- Fields], "").
input(K, "boolean") ->
    ["<label>", K, " <select name=\"", K, "\">",
     invalid_choice(K),
     "<option value=\"false\"{{#data.selected.", K, ".false}} selected{{/data.selected.", K, ".false}}>false</option>",
     "<option value=\"true\"{{#data.selected.", K, ".true}} selected{{/data.selected.", K, ".true}}>true</option>",
     "</select></label>\n"];
input(K, "nullable_boolean") ->
    ["<label>", K, " <select name=\"", K, "\">",
     invalid_choice(K),
     "<option value=\"\"{{#data.selected.", K, ".unset}} selected{{/data.selected.", K, ".unset}}>unset</option>",
     "<option value=\"false\"{{#data.selected.", K, ".false}} selected{{/data.selected.", K, ".false}}>false</option>",
     "<option value=\"true\"{{#data.selected.", K, ".true}} selected{{/data.selected.", K, ".true}}>true</option>",
     "</select></label>\n"];
input(K, T) ->
    ["<label>", K, " <input name=\"", K, "\" value=\"{{data.values.", K, "}}\"",
     case T of "integer" -> " inputmode=\"numeric\"";
         "nullable_integer" -> " inputmode=\"numeric\""; _ -> "" end,
     "></label>\n", case T of "nullable_integer" -> "<small>Leave blank for null.</small>\n"; _ -> "" end].
invalid_choice(K) ->
    ["{{#data.selected.", K, ".invalid}}<option value=\"{{data.values.", K,
     "}}\" selected>Invalid value: {{data.values.", K, "}}</option>{{/data.selected.", K, ".invalid}}"].
field_errors(K, T) ->
    Message = case T of
        "text" -> "Enter valid text.";
        "integer" -> "Enter a whole number.";
        "boolean" -> "Choose true or false.";
        "nullable_text" -> "Enter valid text or leave blank.";
        "nullable_integer" -> "Enter a whole number or leave blank.";
        "nullable_boolean" -> "Choose true, false, or unset."
    end,
    ["{{#data.field_errors.", K, "}}<p class=\"field-error\">", K, ": ", Message,
     "</p>{{/data.field_errors.", K, "}}\n"].
details(Fields) -> join([["<dt>", K, "</dt><dd>{{data.values.", K, "}}</dd>\n"] || {K, _} <- Fields], "").
module(App, Name, Suffix) -> App ++ "_" ++ lists:flatten(lists:join("_", string:split(Name, "/", all))) ++ Suffix.
file(Bundle, Template, Path, Vars) -> zev_cli_scaffold:create(Path, zev_cli_scaffold:template(Bundle, Template, Vars)).
join(Parts, Separator) -> lists:flatten(lists:join(Separator, Parts)).
route_instructions(_, _, true) -> [];
route_instructions(App, Routes, false) -> ["\nAdd to ", App, ":routes/0:\n    ", lists:join(",\n    ", Routes), "\n"].
resource_route_instructions(_, _, _, true) -> [];
resource_route_instructions(App, Page, Database, false) ->
    ["\nAdd to ", App, ":routes/0 within your access policy:\n    zev_web:group([zev:browser(), fun ", Database,
     ":assign/2], ", Page, ":routes())\n"].
fail(Message) -> throw({cli_error, Message}).

blog(Bundle, Root, App, Name, Options) ->
    zev_cli_scaffold:existing_app_name(Name),
    Path = required_path(Options),
    case Path =/= "/" andalso not lists:member($:, Path) of
        true -> ok;
        false -> fail("Blog --path must be a non-root literal collection path, e.g. /journal.")
    end,
    Alias = list_to_atom(Name),
    Page = module(App, Name, "_blog_page"),
    Layout = "layouts/blog_" ++ Name,
    Vars = [{"APP", App}, {"NAME", Name}, {"PAGE", Page}, {"PATH", Path}, {"LAYOUT", Layout}],
    Specs = [{"blog_page.erl.tpl", "src/" ++ Page ++ ".erl"},
        {"blog_tests.erl.tpl", "test/" ++ Page ++ "_tests.erl"},
        {"blog_index.mustache.tpl", "priv/views/blog_" ++ Name ++ "/index.mustache"},
        {"blog_layout.mustache.tpl", "priv/views/" ++ Layout ++ ".mustache"},
        {"blog_feature.mustache.tpl", "priv/views/" ++ Layout ++ "_feature.mustache"},
        {"blog_post.md.tpl", "priv/content/" ++ Name ++ "/welcome.md"},
        {"blog_feature.md.tpl", "priv/content/" ++ Name ++ "/field-notes/index.md"},
        {"blog_feature.css.tpl", "priv/content/" ++ Name ++ "/field-notes/feature.css"},
        {"blog_setup.md.tpl", "docs/generated/" ++ Name ++ "_blog.md"}],
    Files = [file(Bundle, Template, Dest, Vars) || {Template, Dest} <- Specs],
    ArticlePath = Path ++ "/:entry",
    zev_cli_scaffold:check_routes(Root, App,
        [{"GET", P, ~"unused"} || P <- [Path | zev_cli_scaffold:content_paths(list_to_binary(ArticlePath))]]),
    Settings = #{directory => list_to_binary("priv/content/" ++ Name),
        path => list_to_binary(ArticlePath), index => list_to_atom(Page), layout => list_to_binary(Layout),
        layouts => #{~"feature" => list_to_binary(Layout ++ "_feature")}},
    Configured = zev_cli_optional:collection(Root, App, Alias, Settings, Files),
    {Plan, []} = zev_cli_optional:plan(#{root => Root, build_root => Root, app => App}, [content], Configured),
    {Plan, ["\nBlog listing: ", Path, ". Existing home route and site layout are preserved.\n",
        "Read docs/generated/", Name, "_blog.md, then run bin/zev build, bin/zev test, and bin/zev server.\n"]}.
