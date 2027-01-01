%% Explicit single-node storage setup for the optional web integration.
%% Configuration never starts Mnesia; startup never installs missing tables.
-module(zev_supabase_web_storage).
-moduledoc false.
-compile(warn_missing_doc).
-export([from_env/3, browser_store/1, children/1, start/1, install/1]).

from_env(Settings, Table, Env) ->
    case zev_env:get("SESSION_STORE", ~"memory", Env) of
        ~"memory" -> Settings;
        ~"mnesia" ->
            require(is_atom(Table) andalso Table =/= undefined andalso Table =/= schema,
                ~"SESSION_STORE", session_table_required),
            Directory = zev_env:required("SESSION_DATA_DIR", Env),
            require(binary:match(Directory, <<0>>) =:= nomatch, ~"SESSION_DATA_DIR", invalid_directory),
            Durable = provider_store(Settings, Table, Env),
            Durable#{browser_storage => #{table => Table, directory => native_path(Directory)}};
        _ -> error({invalid_environment, ~"SESSION_STORE", expected_memory_or_mnesia}, [])
    end.

native_path(Bytes) ->
    case file:native_name_encoding() of
        utf8 -> unicode:characters_to_list(Bytes);
        latin1 -> binary_to_list(Bytes)
    end.

provider_store(#{mode := local} = Settings, _, _) -> Settings;
provider_store(#{mode := supabase, authority := Authority} = Settings, Table, Env) ->
    require(is_atom(Authority) andalso Authority =/= undefined andalso Authority =/= schema
        andalso Authority =/= Table, ~"SESSION_STORE", distinct_local_authority_required),
    Options = maps:get(authority_options, Settings, #{}),
    require(not maps:is_key(store, Options), ~"SESSION_STORE", authority_store_already_configured),
    Encoded = token_key(Env),
    Key = try
        Decoded = base64:decode(Encoded),
        true = byte_size(Decoded) =:= 32,
        true = base64:encode(Decoded) =:= Encoded,
        Decoded
    catch _:_ -> error({invalid_environment, ~"SUPABASE_TOKEN_KEY", expected_base64_32_bytes}, []) end,
    Settings#{authority_options => Options#{store => {mnesia, #{table => Authority, key => Key}}}}.

%% Each name follows zev_env's host-over-fallback precedence. Supplying both
%% sources is an error; never silently choose a different encryption key.
token_key(Env) ->
    case {zev_env:get("SUPABASE_TOKEN_KEY", <<>>, Env),
          zev_env:get("SUPABASE_TOKEN_KEY_FILE", <<>>, Env)} of
        {<<>>, <<>>} -> zev_env:reveal(zev_env:secret("SUPABASE_TOKEN_KEY", Env));
        {_, <<>>} -> zev_env:reveal(zev_env:secret("SUPABASE_TOKEN_KEY", Env));
        {<<>>, _} ->
            trim_newlines(zev_env:reveal(zev_env:secret_file("SUPABASE_TOKEN_KEY_FILE", Env)));
        _ -> error({invalid_environment, ~"SUPABASE_TOKEN_KEY", conflicting_sources}, [])
    end.

trim_newlines(<<>>) -> <<>>;
trim_newlines(Value) ->
    Size = byte_size(Value) - 1,
    case Value of
        <<Rest:Size/binary, Byte>> when Byte =:= 10; Byte =:= 13 -> trim_newlines(Rest);
        _ -> Value
    end.

browser_store(#{browser_storage := #{table := Table}}) -> {zev_session_mnesia, Table};
browser_store(_) -> memory.
children(#{browser_storage := #{table := Table}}) -> [zev_session_mnesia:child_spec(#{table => Table})];
children(_) -> [].

start(#{browser_storage := #{directory := Directory}}) ->
    try
        ok = check_legacy_path(Directory),
        case application:load(mnesia) of
            ok -> ok;
            {error, {already_loaded, mnesia}} -> ok
        end,
        case lists:keymember(mnesia, 1, application:which_applications()) of
            false -> ok = application:set_env(mnesia, dir, Directory);
            true ->
                {ok, Existing} = application:get_env(mnesia, dir),
                case filename:absname(Existing) =:= filename:absname(Directory) of
                    true -> ok;
                    false -> error({supabase_web_storage, directory_conflict}, [])
                end
        end,
        {ok, _} = application:ensure_all_started(mnesia),
        ok
    catch
        error:{supabase_web_storage, directory_conflict} -> error({supabase_web_storage, directory_conflict}, []);
        _:_ -> error({supabase_web_storage, startup_failed}, [])
    end;
start(_) -> ok.

%% Prior releases treated UTF-8 bytes as code points. Refuse to select a
%% different database if that path exists or cannot be inspected. Check
%% at startup, when mounts and the working directory have been selected.
check_legacy_path(Directory) ->
    case file:native_name_encoding() of
        latin1 -> ok;
        utf8 -> check_utf8_path(Directory)
    end.

check_utf8_path(Directory) ->
    case binary_to_list(unicode:characters_to_binary(Directory)) of
        Directory -> ok;
        Legacy ->
            case file:read_link_info(Legacy) of
                {error, enoent} -> ok;
                _ -> error({supabase_web_storage, directory_conflict}, [])
            end
    end.

install(#{browser_storage := #{table := Table}} = Settings) ->
    ok = start(Settings),
    ok = zev_session_mnesia:install(#{table => Table}),
    install_authority(Settings);
install(Settings) -> install_authority(Settings).

install_authority(#{mode := supabase, client := Client, authority := Authority,
        authority_options := #{store := Store} = Options}) when Store =/= memory ->
    zev_supabase_sessions:install(Options#{client => Client, name => Authority});
install_authority(_) -> ok.

require(true, _, _) -> ok;
require(false, Name, Reason) -> error({invalid_environment, Name, Reason}, []).
