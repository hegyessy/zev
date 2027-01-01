%% An opt-in overlay: no routes, scripts, or policy changes without the watcher.
-module(zev_dev_browser).
-moduledoc false.
-compile(warn_missing_doc).
-export([enable/2, enable/1, disable/1, overlay/4, inject/4, policy/2]).

-define(LETTER(C), (C >= $a andalso C =< $z orelse C >= $A andalso C =< $Z)).
-define(SPACE(C), (C =:= $\s orelse C =:= $\t orelse C =:= $\n orelse C =:= $\f orelse C =:= $\r)).

enable(Module) -> enable(Module, sse).
enable(Module, Transport) ->
    {ok, Script} = file:read_file(filename:join(code:priv_dir(zev_dev), "reload.js")),
    Token = binary:encode_hex(crypto:strong_rand_bytes(16)),
    Prefix = <<"/_zev/dev/", Token/binary>>,
    Options = #{script => Script, client => <<Prefix/binary, "/client.js">>,
        version_url => <<Prefix/binary, "/version">>, events_url => <<Prefix/binary, "/events">>,
        module => Module, owner => self(), transport => Transport},
    zev_resources:set_overlay(Module, fun(Ctx, App, Version) ->
        overlay(Ctx, App, Version, Options)
    end).
disable(Module) -> zev_resources:clear_overlay(Module).

overlay(#{request := #{path := Path, method := Method}} = Ctx, App, Version,
        #{client := Client, version_url := VersionUrl, script := Script} = Options) ->
    EventsUrl = maps:get(events_url, Options, undefined),
    case Path =:= Client orelse Path =:= VersionUrl orelse Path =:= EventsUrl of
        true when Method =/= <<"GET">>, Method =/= <<"HEAD">> ->
            no_cache(zev_http:header(<<"allow">>, <<"GET, HEAD">>, zev_http:text(405, <<"Method Not Allowed">>)));
        true when Path =:= Client ->
            no_cache(zev_http:response(200, #{<<"content-type">> => <<"text/javascript; charset=utf-8">>}, Script));
        true when Path =:= EventsUrl ->
            #{module := Module, owner := Owner} = Options,
            zev_sse:response([{zev_resources, Module}], fun() ->
                Current = zev_resources:version(Module),
                #{id => Current, event => <<"reload">>, data => Current}
            end, #{authorize => fun() -> is_process_alive(Owner) end});
        true -> no_cache(zev_http:json(#{version => Version}));
        false -> inject(App(Ctx), Method, Version, Options)
    end.

inject(#{headers := Headers, body := Body} = Response, Method, Version, Options) ->
    Type = string:lowercase(maps:get(<<"content-type">>, Headers, <<>>)),
    Eligible = hd(binary:split(Type, <<";">>)) =:= <<"text/html">> andalso
        not maps:is_key(<<"content-encoding">>, Headers) andalso
        not maps:is_key(<<"content-disposition">>, Headers),
    case Eligible of
        false -> Response;
        true ->
            Html = iolist_to_binary(Body),
            case re:run(Html, ~B/<html(?:\s|>)/, [caseless, {capture, none}]) =:= match
                    andalso closing_body(Html, 0, nomatch) of
                Offset when is_integer(Offset) -> add_script(Response, Html, Offset, Method, Version, Options);
                _ -> Response %% Fragments remain fragments, as do documents that omit the closing tag.
            end
    end.

%% The offset of the document's last `</body>` tag. The same characters are text,
%% not a tag, inside a comment, a quoted attribute value, or a script, style,
%% textarea or title element; a script tag written there would break the page.
%% This follows the HTML tokenizer only as far as that needs. It does not know
%% the rarer text-only elements or `<!--` escapes inside a script, and it takes
%% `/>` on one of the four elements as the self-closing form wherever it occurs.
closing_body(Html, From, Last) ->
    case binary:match(Html, ~"<", [{scope, {From, byte_size(Html) - From}}]) of
        nomatch -> Last;
        {At, _} ->
            case binary:part(Html, At + 1, byte_size(Html) - At - 1) of
                <<"!--", _/binary>> -> continue(Html, past(Html, ~"-->", At + 2), Last);
                <<$/, C, _/binary>> = Tag when ?LETTER(C) ->
                    case {tag_end(Tag, At + 1), name(Tag, [])} of
                        {nomatch, _} -> Last;
                        {End, "/body"} -> closing_body(Html, End, At);
                        {End, _} -> closing_body(Html, End, Last)
                    end;
                <<C, _/binary>> = Tag when ?LETTER(C) ->
                    Name = name(Tag, []),
                    case {tag_end(Tag, At + 1), lists:member(Name, ["script", "style", "textarea", "title"])} of
                        {nomatch, _} -> Last;
                        %% Inline SVG and MathML close these elements with `/>`.
                        %% Such a tag holds no text to skip.
                        {End, true} when binary_part(Html, End - 2, 1) =/= ~"/" ->
                            continue(Html, text_end(Html, Name, End), Last);
                        {End, _} -> closing_body(Html, End, Last)
                    end;
                %% `<!doctype html>`, and what the parser turns into a comment.
                <<C, _/binary>> when C =:= $!; C =:= $?; C =:= $/ -> continue(Html, past(Html, ~">", At + 1), Last);
                _ -> closing_body(Html, At + 1, Last)
            end
    end.

%% Text that never closes runs to the end of the document.
continue(_, nomatch, Last) -> Last;
continue(Html, From, Last) -> closing_body(Html, From, Last).

past(Html, Pattern, From) ->
    case binary:match(Html, Pattern, [{scope, {From, byte_size(Html) - From}}]) of
        {At, Length} -> At + Length;
        nomatch -> nomatch
    end.

%% The element's text ends at its own closing tag, which is then read as a tag.
text_end(Html, Name, From) ->
    case re:run(Html, ["</", Name, ~B"[\s/>]"], [caseless, {offset, From}, {capture, first, index}]) of
        {match, [{At, _}]} -> At;
        nomatch -> nomatch
    end.

%% A tag name in lower case, with the `/` of a closing tag.
name(<<C, _/binary>>, Name) when C =:= $>; ?SPACE(C) -> lists:reverse(Name);
name(<<$/, _/binary>>, [_ | _] = Name) -> lists:reverse(Name);
name(<<C, Rest/binary>>, Name) when C >= $A, C =< $Z -> name(Rest, [C + 32 | Name]);
name(<<C, Rest/binary>>, Name) -> name(Rest, [C | Name]);
name(<<>>, Name) -> lists:reverse(Name).

%% A tag ends at the first `>` outside a quoted attribute value. A quote opens a
%% value only after `=`; anywhere else it is an ordinary character.
tag_end(<<$>, _/binary>>, At) -> At + 1;
tag_end(<<$=, Rest/binary>>, At) -> value(Rest, At + 1);
tag_end(<<_, Rest/binary>>, At) -> tag_end(Rest, At + 1);
tag_end(<<>>, _) -> nomatch.

value(<<C, Rest/binary>>, At) when ?SPACE(C) -> value(Rest, At + 1);
value(<<Quote, Rest/binary>>, At) when Quote =:= $"; Quote =:= $' ->
    case binary:match(Rest, <<Quote>>) of
        {Length, _} ->
            <<_:Length/binary, _, After/binary>> = Rest,
            tag_end(After, At + Length + 2);
        nomatch -> nomatch
    end;
value(Rest, At) -> unquoted(Rest, At).

unquoted(<<C, _/binary>> = Rest, At) when C =:= $>; ?SPACE(C) -> tag_end(Rest, At);
unquoted(<<_, Rest/binary>>, At) -> unquoted(Rest, At + 1);
unquoted(<<>>, _) -> nomatch.

add_script(#{headers := Headers} = Response, Html, Offset, Method, Version, Options) ->
    Nonce = binary:encode_hex(crypto:strong_rand_bytes(16)),
    case policy(maps:get(<<"content-security-policy">>, Headers, undefined), Nonce) of
        unsupported -> Response;
        Policy ->
            Auto = case Method of <<"GET">> -> <<"true">>; <<"HEAD">> -> <<"true">>; _ -> <<"false">> end,
            #{client := Client, version_url := VersionUrl} = Options,
            %% All interpolated values originate here, never from the request.
            Events = maps:get(events_url, Options, <<>>),
            Transport = atom_to_binary(maps:get(transport, Options, polling)),
            Tag = [<<"<script data-events-url=\"">>, Events, <<"\" data-transport=\"">>, Transport,
                <<"\" defer nonce=\"">>, Nonce, <<"\" src=\"">>, Client,
                <<"\" data-version-url=\"">>, VersionUrl, <<"\" data-version=\"">>, Version,
                <<"\" data-auto=\"">>, Auto, <<"\"></script>\n">>],
            <<Before:Offset/binary, After/binary>> = Html,
            H0 = maps:without([<<"etag">>, <<"last-modified">>], Headers),
            H1 = case Policy of undefined -> H0; _ -> H0#{<<"content-security-policy">> => Policy} end,
            no_cache(Response#{headers => H1, body => [Before, Tag, After]})
    end.

no_cache(Response) -> zev_http:header(<<"cache-control">>, <<"no-store">>, Response).

%% Only development responses get a nonce for this script and same-origin polling.
%% Never introduce unsafe-inline/eval or remove unrelated application directives.
policy(undefined, _) -> undefined;
policy(Policy, Nonce) ->
    Parts = [re:split(string:trim(P), ~B/\s+/, [{return, binary}, trim]) ||
        P <- binary:split(Policy, <<";">>, [global]), string:trim(P) =/= <<>>],
    Directives = lists:foldr(fun([K | V], Acc) -> Acc#{string:lowercase(K) => V} end, #{}, Parts),
    case binary:match(Policy, <<",">>) =/= nomatch orelse maps:is_key(<<"sandbox">>, Directives) of
        true -> unsupported;
        false ->
            Default = maps:get(<<"default-src">>, Directives, [<<"*">>]),
            Script = maps:get(<<"script-src-elem">>, Directives,
                maps:get(<<"script-src">>, Directives, Default)),
            Connect = maps:get(<<"connect-src">>, Directives, Default),
            %% script-src-elem does not change event-handler or eval policy.
            ScriptSource = case lists:member(<<"'unsafe-inline'">>, Script) andalso
                not lists:any(fun nonce_or_hash/1, Script) of
                true -> <<"'self'">>; %% Adding a nonce would disable existing inline scripts.
                false -> <<"'nonce-", Nonce/binary, "'">>
            end,
            WithScript = case lists:any(fun(K) -> maps:is_key(K, Directives) end,
                    [<<"script-src-elem">>, <<"script-src">>, <<"default-src">>]) of
                true -> Directives#{<<"script-src-elem">> => add_source(Script, ScriptSource)};
                false -> Directives
            end,
            Updated = case maps:is_key(<<"connect-src">>, Directives) orelse
                    maps:is_key(<<"default-src">>, Directives) of
                true -> WithScript#{<<"connect-src">> => add_source(Connect, <<"'self'">>)};
                false -> WithScript
            end,
            iolist_to_binary(lists:join(<<"; ">>,
                [lists:join(<<" ">>, [K | V]) || {K, V} <- lists:sort(maps:to_list(Updated))]))
    end.
add_source(Sources, Source) -> lists:usort([Source | lists:delete(<<"'none'">>, Sources)]).

nonce_or_hash(<<"'nonce-", _/binary>>) -> true;
nonce_or_hash(<<"'sha256-", _/binary>>) -> true;
nonce_or_hash(<<"'sha384-", _/binary>>) -> true;
nonce_or_hash(<<"'sha512-", _/binary>>) -> true;
nonce_or_hash(_) -> false.
