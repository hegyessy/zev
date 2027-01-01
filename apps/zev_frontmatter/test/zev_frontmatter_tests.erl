-module(zev_frontmatter_tests).
-include_lib("eunit/include/eunit.hrl").

source_boundaries_test() ->
    Source = <<"# Article\n\n---\nNot front matter\n">>,
    ?assertEqual({#{}, Source}, zev_frontmatter:parse(Source)),
    ?assertEqual({#{}, <<"# Body\n">>}, zev_frontmatter:parse(<<"---\n---\n# Body\n">>)),
    ?assertEqual({#{<<"title">> => <<"Café"/utf8>>}, <<"# Body\r\n">>},
        zev_frontmatter:parse(<<239,187,191,"---\r\ntitle: Café\r\n---\r\n# Body\r\n"/utf8>>)),
    ?assertError(frontmatter_missing_delimiter, zev_frontmatter:parse(<<"---\ntitle: Missing\n">>)).

yaml_values_test() ->
    {Meta, <<"body">>} = zev_frontmatter:parse(~"""
        ---
        title: 'A: title'
        draft: false
        date: 2026-10-04
        tags: [erlang, design]
        author: {name: Ada}
        summary: |
          Two lines
          of prose
        count: 4
        legacy: yes
        empty: null
        ---
        body
        """),
    ?assertEqual(false, maps:get(<<"draft">>, Meta)),
    ?assertEqual(<<"2026-10-04">>, maps:get(<<"date">>, Meta)),
    ?assertEqual([<<"erlang">>, <<"design">>], maps:get(<<"tags">>, Meta)),
    ?assertEqual(#{<<"name">> => <<"Ada">>}, maps:get(<<"author">>, Meta)),
    ?assertEqual(<<"Two lines\nof prose\n">>, maps:get(<<"summary">>, Meta)),
    ?assertEqual(<<"yes">>, maps:get(<<"legacy">>, Meta)),
    ?assertEqual(null, maps:get(<<"empty">>, Meta)).

invalid_yaml_test() ->
    ?assertError({frontmatter_decode_failed, {error, {duplicate_frontmatter_key, <<"title">>, 3}}},
        zev_frontmatter:parse(<<"---\ntitle: One\ntitle: Two\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_expected_mapping}},
        zev_frontmatter:parse(<<"---\n- not a mapping\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_expected_text_key}},
        zev_frontmatter:parse(<<"---\n1: number key\n---\n">>)),
    ?assertException(error, {frontmatter_decode_failed, {error, {invalid_yaml, _, _, _}}},
        zev_frontmatter:parse(<<"---\ntitle: [unfinished\n---\n">>)),
    ?assertException(error, {frontmatter_decode_failed, _},
        zev_frontmatter:parse(<<"---\nvalue: !<tag:yaml.org,2002:erlang/atom> never_make_this_atom\n---\n">>)).

bounded_input_and_custom_decoder_test() ->
    %% The limit counts each line with its line ending: 24576 bytes.
    Fits = binary:copy(<<"a">>, 24575),
    ?assertEqual({#{Fits => <<>>}, <<>>}, zev_frontmatter:parse(<<"---\n", Fits/binary, "\n---\n">>,
        fun(Yaml) -> #{string:trim(Yaml) => <<>>} end)),
    Huge = <<Fits/binary, "a">>,
    ?assertError(frontmatter_size_limit, zev_frontmatter:parse(<<"---\n", Huge/binary, "\n---\n">>)),
    ?assertError(frontmatter_size_limit, zev_frontmatter:parse(<<"---\n", Huge/binary, "\n---\n">>,
        fun(_) -> #{} end)),
    Parse = fun(<<"title: mine\n">>) -> #{<<"title">> => <<"Custom">>} end,
    ?assertEqual({#{<<"title">> => <<"Custom">>}, <<"body">>},
        zev_frontmatter:parse(<<"---\ntitle: mine\n---\nbody">>, Parse)).

%% The decoder runs in its own process. A caller that is killed while it
%% works must not leave it running.
worker_stops_with_its_caller_test() ->
    Test = self(),
    Busy = fun(_) -> Test ! {worker, self()}, receive after infinity -> ok end end,
    Caller = spawn(fun() -> zev_frontmatter:parse(~"---\ntitle: One\n---\n", Busy) end),
    Worker = receive {worker, Pid} -> Pid after 1000 -> error(no_worker) end,
    Monitor = monitor(process, Worker),
    exit(Caller, kill),
    receive {'DOWN', Monitor, process, Worker, _} -> ok
    after 1000 -> exit(Worker, kill), error(worker_outlived_its_caller) end.

%% A failed decoder is an error in the caller, never an exit signal to it.
worker_failures_return_as_errors_test() ->
    Source = ~"---\ntitle: One\n---\nbody",
    Outcomes = fun() ->
        [try zev_frontmatter:parse(Source, Decode) catch error:Reason -> Reason end || Decode <- [
            fun(_) -> #{~"title" => ~"Custom"} end,
            fun(_) -> error(boom) end,
            fun(_) -> exit(stop) end,
            fun(_) -> throw(stop) end,
            fun(_) -> exit(self(), kill) end]]
    end,
    Expected = [{#{~"title" => ~"Custom"}, ~"body"},
        {frontmatter_decode_failed, {error, boom}},
        {frontmatter_decode_failed, {exit, stop}},
        {frontmatter_decode_failed, {throw, stop}},
        frontmatter_memory_limit],
    %% The caller is told in the same way whether or not it traps exits, and
    %% finds nothing else in its mailbox.
    [begin
        {Caller, Monitor} = spawn_monitor(fun() ->
            process_flag(trap_exit, Trap),
            Result = Outcomes(),
            exit({Result, process_info(self(), messages)})
        end),
        receive {'DOWN', Monitor, process, Caller, Exit} ->
            ?assertEqual({Expected, {messages, []}}, Exit)
        end
     end || Trap <- [false, true]].

%% A decoder that outgrows the worker's heap is stopped. The author is told
%% the front matter is too large, not that something was killed.
memory_limit_is_a_named_error_test() ->
    ?assertError(frontmatter_memory_limit, zev_frontmatter:parse(~"---\ntitle: One\n---\n",
        fun(_) -> #{~"list" => lists:seq(1, 3000000)} end)),
    %% Unclosed nesting costs the YAML decoder far more than its bytes.
    Nested = iolist_to_binary([~"a: ", binary:copy(~"[", 12000), binary:copy(~"]", 12000)]),
    ?assertError(frontmatter_memory_limit, zev_frontmatter:parse(<<"---\n", Nested/binary, "\n---\n">>)).

%% The documented size limit is the one valid YAML reaches: the densest
%% shapes, filled to that limit, load within the worker's heap.
valid_yaml_at_the_size_limit_loads_test_() ->
    Limit = 24576,
    Fill = fun(Head, Item, Tail) ->
        Count = (Limit - byte_size(Head) - byte_size(Tail)) div byte_size(Item),
        {Count, <<Head/binary, (binary:copy(Item, Count))/binary, Tail/binary>>}
    end,
    Keys = fun Keys(I, Size, Acc) ->
        Line = <<"key", (integer_to_binary(I))/binary, ": v\n">>,
        case Size + byte_size(Line) > Limit of
            true -> {I - 1, iolist_to_binary(lists:reverse(Acc))};
            false -> Keys(I + 1, Size + byte_size(Line), [Line | Acc])
        end
    end,
    Loads = fun({Count, Yaml}, Size) ->
        ?assert(byte_size(Yaml) > Limit - 64 andalso byte_size(Yaml) =< Limit),
        {Meta, <<>>} = zev_frontmatter:parse(<<"---\n", Yaml/binary, "---\n">>),
        ?assertEqual(Count, Size(Meta))
    end,
    Items = fun(#{~"list" := List}) -> length(List) - 1 end,
    {timeout, 60, [
        ?_test(Loads(Keys(1, 0, []), fun map_size/1)),
        ?_test(Loads(Fill(~"list: [", ~"a,", ~"b]\n"), Items)),
        ?_test(Loads(Fill(~"list: [", ~"1,", ~"2]\n"), Items)),
        ?_test(Loads(Fill(~"list: [", ~"[a],", ~"b]\n"), Items)),
        ?_test(Loads(Fill(~"list: [", ~"[[[[1]]]],", ~"b]\n"), Items)),
        ?_test(Loads(Fill(~"list:\n- last\n", ~"-\n", <<>>), Items)),
        ?_test(Loads(Fill(~"summary: |\n", ~"  Prose.\n", <<>>),
            fun(#{~"summary" := Summary}) -> byte_size(Summary) div 7 end))]}.

metadata_names_and_depth_test() ->
    Key = <<"custom-key-", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    {Map, _} = zev_frontmatter:parse(<<"---\n", Key/binary, ": text\n---\n">>),
    ?assertEqual(<<"text">>, maps:get(Key, Map)),
    ?assertError(badarg, binary_to_existing_atom(Key)),
    Nested = iolist_to_binary([binary:copy(<<"{x: ">>, 18), <<"value">>, binary:copy(<<"}">>, 18)]),
    ?assertError({frontmatter_decode_failed, {error, frontmatter_depth_limit}},
        zev_frontmatter:parse(<<"---\n", Nested/binary, "\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, {duplicate_frontmatter_key, <<"name">>, 2}}},
        zev_frontmatter:parse(<<"---\nauthor: {name: Ada, name: Bob}\n---\n">>)).

%% yamerl 0.10.0 loads each of these shapes as different data, so they are
%% rejected with the source line; the opening delimiter is line 1.
-define(assertUnsupported(Feature, Line, Source),
    ?assertError({frontmatter_decode_failed, {error, {unsupported_frontmatter_yaml, Feature, Line}}},
        zev_frontmatter:parse(Source))).

anchors_and_aliases_are_rejected_test() ->
    ?assertUnsupported(anchor, 2, <<"---\ntags: &t [erlang, design]\nrelated: *t\n---\nBody\n">>),
    ?assertUnsupported(anchor, 3, <<"---\ntitle: One\nm: &m {x: 1}\nn: *m\n---\n">>),
    ?assertUnsupported(anchor, 3, <<"---\ntitle: One\nbase: &base\n  x: 1\ncopy: *base\n---\n">>),
    ?assertUnsupported(anchor, 3, <<"---\nlist:\n  - &first one\n  - *first\n---\n">>),
    %% Nothing follows the anchor for yamerl to attach it to.
    ?assertUnsupported(anchor, 3, <<"---\ntitle: One\nlast: &name\n---\n">>),
    ?assertUnsupported(alias, 3, <<"---\ntitle: One\nrelated: *missing\n---\n">>),
    ?assertUnsupported(alias, 2, <<"---\nnote: *not* an alias\n---\n">>),
    %% Reported in document order, ahead of a later syntax error.
    ?assertUnsupported(anchor, 2, <<"---\ntags: &t [a]\nbroken: [unfinished\n---\n">>).

merge_keys_are_rejected_test() ->
    ?assertUnsupported(merge_key, 3, <<"---\nchild:\n  <<: {x: 1}\n  y: 2\n---\n">>),
    ?assertUnsupported(merge_key, 2, <<"---\nchild: {<<: {x: 1}, y: 2}\n---\n">>),
    ?assertUnsupported(merge_key, 3, <<"---\ntitle: One\n<<: *base\n---\n">>),
    %% The anchor that a merge key refers to comes first.
    ?assertUnsupported(anchor, 2,
        <<"---\nbase: &base\n  x: 1\nchild:\n  <<: *base\n  y: 2\n---\n">>).

tab_indentation_is_rejected_test() ->
    ?assertUnsupported(tab_indentation, 3, <<"---\na:\n\tb: 1\n---\n">>),
    ?assertUnsupported(tab_indentation, 3, <<"---\r\na:\r\n\tb: 1\r\n---\r\n">>),
    ?assertUnsupported(tab_indentation, 4, <<"---\na:\n  b: 1\n\tc: 2\n---\n">>),
    ?assertUnsupported(tab_indentation, 4, <<"---\na:\n  b: 1\n  \tc: 2\n---\n">>),
    ?assertUnsupported(tab_indentation, 3, <<"---\ntags:\n\t- erlang\n\t- design\n---\n">>),
    ?assertUnsupported(tab_indentation, 3, <<"---\ntags: [\n\terlang,\n\tdesign\n]\n---\n">>),
    ?assertUnsupported(tab_indentation, 2, <<"---\n\ttitle: One\n---\n">>),
    %% yamerl would read this comment and the next line as one key.
    ?assertUnsupported(tab_indentation, 3, <<"---\na:\n\t# note\n  b: 1\n---\n">>),
    ?assertUnsupported(tab_indentation, 3, <<"---\na:\n\t\n  b: 1\n---\n">>),
    ?assertUnsupported(tab_indentation, 4, <<"---\nsummary: |\n  text\n\tmore\n---\n">>).

%% Front matter is one YAML document. A `...` or `---` marker with more text
%% after it starts another, and is reported instead of what follows it.
second_document_is_rejected_test() ->
    ?assertUnsupported(multiple_documents, 3, <<"---\ntitle: One\n...\nmore: 2\n---\n">>),
    %% A block closed with `...` runs on to the next `---` in the body.
    ?assertUnsupported(multiple_documents, 3,
        <<"---\ntitle: One\n...\n# Heading\n\nBody: [text](/a)\n\n---\n\nMore\n">>),
    ?assertUnsupported(multiple_documents, 3, <<"---\r\ntitle: One\r\n...\r\nmore: 2\r\n---\r\n">>),
    %% Neither line is the closing delimiter: it is exactly `---`.
    ?assertUnsupported(multiple_documents, 3, <<"---\ntitle: One\n--- \nmore: 2\n---\n">>),
    ?assertUnsupported(multiple_documents, 4, <<"---\ntitle: One\ndraft: true\n--- # end\n\n---\n">>),
    ?assertUnsupported(multiple_documents, 3, <<"---\ntitle: One\n...\n%YAML 1.2\n---\n">>),
    %% Reported ahead of a syntax error in the text after the marker.
    ?assertUnsupported(multiple_documents, 3, <<"---\ntitle: One\n...\n[unfinished\n---\n">>),
    %% In document order: the anchor comes first.
    ?assertUnsupported(anchor, 2, <<"---\nbase: &base 1\n...\nmore: 2\n---\n">>).

document_markers_without_a_second_document_load_test() ->
    Load = fun(Yaml) ->
        {Meta, <<"body">>} = zev_frontmatter:parse(<<"---\n", Yaml/binary, "---\nbody">>),
        Meta
    end,
    One = #{<<"title">> => <<"One">>},
    ?assertEqual(One, Load(<<"title: One\n...\n">>)),
    ?assertEqual(One, Load(<<"title: One\n...\n\n# A comment\n">>)),
    ?assertEqual(One, Load(<<"title: One\n... # done\n...\n">>)),
    ?assertEqual(One, Load(<<"--- \ntitle: One\n">>)),
    ?assertEqual(One, Load(<<"%YAML 1.2\n--- \ntitle: One\n">>)),
    ?assertEqual(#{}, Load(<<"...\n">>)),
    %% Dots and dashes that are text.
    ?assertEqual(#{<<"note">> => <<"wait...">>, <<"rule">> => <<"--- x">>, <<"text">> => <<"...\n--- a\n">>,
        <<"quoted">> => <<"a ... b">>, <<"plain">> => <<"a ... b">>},
        Load(<<"note: wait...\nrule: '--- x'\ntext: |\n  ...\n  --- a\nquoted: \"a\n  ...\n  b\"\nplain: a\n  ...\n  b\n">>)).

%% yamerl gives invalid UTF-8 a byte offset and no line.
invalid_utf8_names_its_line_test() ->
    Invalid = fun(Line, Source) ->
        ?assertError({frontmatter_decode_failed, {error, {invalid_frontmatter_utf8, Line}}},
            zev_frontmatter:parse(Source))
    end,
    Invalid(3, <<"---\ntitle: One\nname: caf", 233, "\n---\n">>),
    Invalid(3, <<"---\r\ntitle: One\r\nname: \"caf", 233, "\"\r\n---\r\n">>),
    Invalid(2, <<"---\n# caf", 233, "\ntitle: One\n---\n">>),
    Invalid(4, <<"---\ntitle: One\nsummary: |\n  truncated ", 226, 130, "\n---\n">>),
    Invalid(2, <<"---\n", 255, 254, "t", 0, "\n---\n">>),
    %% The first invalid byte, ahead of unsupported YAML and syntax errors.
    Invalid(2, <<"---\na: caf", 233, "\nb: &anchor [unfinished\n---\n">>),
    %% A custom decoder receives the block as written.
    ?assertEqual({#{<<"bytes">> => <<233, "\n">>}, <<>>},
        zev_frontmatter:parse(<<"---\n", 233, "\n---\n">>, fun(Yaml) -> #{<<"bytes">> => Yaml} end)).

%% yamerl fails with function_clause on a control character in a key or in
%% plain or quoted text.
control_character_names_its_line_test() ->
    Invalid = fun(Line, Source) ->
        ?assertError({frontmatter_decode_failed, {error, {invalid_frontmatter_character, Line}}},
            zev_frontmatter:parse(Source))
    end,
    Invalid(3, <<"---\ntitle: One\nnote: a", 7, "b\n---\n">>),
    Invalid(2, <<"---\ntitle: \"a", 0, "b\"\nnote: text\n---\n">>),
    Invalid(4, <<"---\ntitle: One\n\nno", 27, "te: text\n---\n">>),
    %% Where yamerl reads one as text it still loads.
    ?assertEqual({#{<<"code">> => <<27, "[0m\n">>, <<"n">> => 1}, <<>>},
        zev_frontmatter:parse(<<"---\ncode: |\n  ", 27, "[0m\nn: 1 # ", 7, "\n---\n">>)).

text_resembling_unsupported_yaml_loads_test() ->
    {Meta, <<>>} = zev_frontmatter:parse(~"""
        ---
        # A comment with &anchor, *alias and <<: merge
        title: Tom & Jerry
        note: five * six and R&D
        url: https://example.com/?a=1&b=2
        quoted: "&anchor *alias <<"
        single: '*emphasis*'
        arrows: <<
        list: [<<, "&a", '*b']
        "<<": quoted key
        summary: |
          &anchor *alias
          <<: merge
        folded: >
          *starred* text
        last: 1 # trailing &anchor *alias
        ---
        """),
    ?assertEqual(#{
        <<"title">> => <<"Tom & Jerry">>,
        <<"note">> => <<"five * six and R&D">>,
        <<"url">> => <<"https://example.com/?a=1&b=2">>,
        <<"quoted">> => <<"&anchor *alias <<">>,
        <<"single">> => <<"*emphasis*">>,
        <<"arrows">> => <<"<<">>,
        <<"list">> => [<<"<<">>, <<"&a">>, <<"*b">>],
        <<"<<">> => <<"quoted key">>,
        <<"summary">> => <<"&anchor *alias\n<<: merge\n">>,
        <<"folded">> => <<"*starred* text\n">>,
        <<"last">> => 1}, Meta),
    ?assertEqual({#{<<"<<">> => 1}, <<>>}, zev_frontmatter:parse(<<"---\n'<<': 1\n---\n">>)).

tabs_in_text_load_test() ->
    Load = fun(Yaml) ->
        {Meta, <<>>} = zev_frontmatter:parse(<<"---\n", Yaml/binary, "---\n">>),
        Meta
    end,
    ?assertEqual(#{<<"a">> => <<"tab\tinside">>, <<"b">> => <<"plain\ttab">>, <<"c">> => 1, <<"d">> => 2},
        Load(<<"a: \"tab\tinside\"\nb: plain\ttab\nc:\t1\nd: 2\t# comment\n">>)),
    ?assertEqual(#{<<"code">> => <<"if x:\n\treturn\n">>, <<"next">> => 1},
        Load(<<"code: |\n  if x:\n  \treturn\nnext: 1\n">>)),
    ?assertEqual(#{<<"folded">> => <<"one\n\n\ttwo\n">>}, Load(<<"folded: >\n  one\n\n  \ttwo\n">>)),
    ?assertEqual(#{<<"quoted">> => <<"first second">>, <<"single">> => <<"third fourth">>},
        Load(<<"quoted: \"first\n\tsecond\"\nsingle: 'third\n\tfourth'\n">>)),
    ?assertEqual(#{<<"a">> => #{<<"b">> => <<"text more text">>}},
        Load(<<"a:\n  b: text\n  \tmore text\n">>)),
    %% Whitespace-only lines.
    ?assertEqual(#{<<"a">> => 1, <<"b">> => 2}, Load(<<"a: 1\n\t\nb: 2\n">>)),
    ?assertEqual(#{}, Load(<<"\t\n">>)).

block_style_nesting_loads_test() ->
    {Meta, <<"body">>} = zev_frontmatter:parse(~"""
        ---
        title: Nested
        author:
          name: Ada
          links:
            - https://example.com
            - label: Code
              tags: [erlang, otp]
        tags:
        - erlang
        - design
        matrix:
          - - 1
            - 2
          - {x: 1, y: [2, 3]}
        ---
        body
        """),
    ?assertEqual(#{
        <<"title">> => <<"Nested">>,
        <<"author">> => #{<<"name">> => <<"Ada">>, <<"links">> => [<<"https://example.com">>,
            #{<<"label">> => <<"Code">>, <<"tags">> => [<<"erlang">>, <<"otp">>]}]},
        <<"tags">> => [<<"erlang">>, <<"design">>],
        <<"matrix">> => [[1, 2], #{<<"x">> => 1, <<"y">> => [2, 3]}]}, Meta).

%% Other syntax errors keep their report, including beside a tab in text.
syntax_errors_keep_their_report_test() ->
    ?assertError({frontmatter_decode_failed, {error, {invalid_yaml, 3, _, _}}},
        zev_frontmatter:parse(<<"---\ntitle: One\ntags: [unfinished\n---\n">>)),
    ?assertError({frontmatter_decode_failed, {error, {invalid_yaml, 5, 1, _}}},
        zev_frontmatter:parse(<<"---\ntext: \"unfinished\n\ttab inside\nmore\n---\n">>)).

%% Large maps and nested sequences must hit the input bound before any
%% decoding. Both used to reach the less predictable worker heap limit.
dense_input_limit_test() ->
    Map = iolist_to_binary([[~"k", integer_to_binary(I), ~": 1\n"] || I <- lists:seq(1, 6000)]),
    Nested = iolist_to_binary([~"key: ", binary:copy(~"[", 30000), binary:copy(~"]", 30000), ~"\n"]),
    lists:foreach(fun(Yaml) ->
        Source = <<"---\n", Yaml/binary, "---\nbody">>,
        ?assertError(frontmatter_size_limit, zev_frontmatter:parse(Source)),
        ?assertError(frontmatter_size_limit, zev_frontmatter:parse(Source, fun(_) -> error(decoded) end))
    end, [Map, Nested]).
