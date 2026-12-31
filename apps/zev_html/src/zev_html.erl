-module(zev_html).
-moduledoc """
Build immutable HTML trees and render UTF-8 HTML iodata.

`element/2,3` and `void/1,2` need no header or parse transform. Children are
trees, UTF-8 binaries, or nested proper lists. In an Erlang shell:

```erlang
Tree = zev_html:element(p, #{class => ~"greeting"}, ~"Hello <Zoë> & 東京"),
iolist_to_binary(zev_html:render(Tree)).
%% => <<"<p class=\"greeting\">Hello &lt;Zoë&gt; &amp; 東京</p>"/utf8>>
```

Include `zev_html/include/zev_html.hrl` for element macros and compiler
diagnostics. `?Section([?H1(Title), ?P(Body)])` calls these same constructors.
Helpers can return a single child or nested lists. Only the final expression
of an Erlang sequence supplies its value.

Binary children are text. Character lists require `text/1`. Numbers, atoms,
maps, and functions are invalid children; `[]` contributes nothing.
`fragment/1` groups siblings; `document/1` wraps an explicit `html` root with a
doctype. Documents cannot nest.

Constructors check their own names, attributes, text and void constraints.
They reuse child nodes without walking their contents. Pass the complete
tree through `normalize/1` or `render/1` to check hand-built nodes and
parent-specific text rules. Rendering escapes ordinary text and attributes.
`raw/1` preserves trusted markup. Escaping does not sanitize URLs, JavaScript,
CSS, or raw HTML. Validation does not cover every HTML nesting rule or SVG/MathML.

Invalid input raises `error({invalid_html, Reason, Path})`; see `path()`.
Reasons: `invalid_child`,
`implicit_charlist`, `improper_children`, `invalid_name`,
`invalid_attribute_name`, `invalid_attributes`, `invalid_text`, `invalid_raw`,
`invalid_utf8`, `incomplete_utf8`, `invalid_document`, `nested_document`,
`invalid_class`, `invalid_classes`,
`{duplicate_attribute, Name}`, `{invalid_boolean_attribute, Name}`,
`{invalid_attribute_value, Name}`, `{not_void, Tag}`, `{void_children, Tag}`,
`{text_only, Tag}`, `{unsupported_element, Tag}`, and
`{unsafe_raw_text, Tag, Hazard}`. Hazard: `closing_tag`, `comment_open`, or
`opening_tag`. Diagnostics omit the full payload.
""".
-compile(warn_missing_doc).
-export([element/2, element/3, void/1, void/2, text/1, raw/1,
         fragment/1, document/1, normalize/1, render/1, classes/1, attrs/1]).
-export_type([tree/0, children/0, name/0, attributes/0, attribute_value/0,
              ordered_attributes/0, class_entry/0, attribute_entry/0, path/0]).

-doc """
Element or attribute name, folded to ASCII lowercase without creating atoms.

Must match `[a-z][a-z0-9_:.-]*` after folding; custom names such as `~"note-card"`
are accepted. Invalid tag names raise `invalid_name`; invalid attribute names
raise `invalid_attribute_name`.
""".
-type name() :: atom() | binary().
-doc """
UTF-8 binary (including empty), `undefined` to omit, or an HTML boolean.

Only recognized presence attributes such as `disabled` accept booleans:
`true` emits the name; `false` omits it. Others, including `hidden`, `aria-*`,
and `data-*`, require binary text. `attrs/1` converts ARIA booleans to text.
""".
-type attribute_value() :: binary() | boolean() | undefined.
-doc """
Constructor attribute map; see `name()` and `attribute_value()`.

Lowercase-name collisions are errors even for omitted values. Constructors
store attributes sorted by binary name.
""".
-type attributes() :: #{name() => attribute_value()}.
-doc """
Tree attribute pairs: lowercase binary names, UTF-8 values or presence `true`.

Hand-built element tuples use this list. Normalization preserves order and
rejects lowercase-name collisions.
""".
-type ordered_attributes() :: [{binary(), binary() | true}].
-doc """
Inspectable HTML node returned by constructors and `normalize/1`.

Text/raw nodes hold UTF-8 binaries; elements hold lowercase names, ordered
attributes, and children. Fragments group siblings; documents hold one `html`
element. Constructor output still requires complete-tree validation through
`normalize/1` or `render/1`. No persistence or network format guarantee.
""".
-type tree() :: {text, binary()} | {raw, binary()} |
                {element, binary(), ordered_attributes(), [tree()]} |
                {fragment, [tree()]} | {document, tree()}.
-doc """
One tree, UTF-8 binary text, or a proper nested list of children.

Lists flatten in order; `[]` contributes nothing. Character lists raise
`implicit_charlist`; use `text/1`. Numbers, atoms (including `false` and
`undefined`), maps, and functions are invalid. Documents are accepted only at
the root of `normalize/1` or `render/1`.
""".
-type children() :: tree() | binary() | [children()].
-doc "A UTF-8 class group, included unconditionally or when its boolean condition is `true`.".
-type class_entry() :: binary() | {binary(), boolean()}.
-doc """
Pair or conditionally included triple for `attrs/1`.

`false` skips name/value validation. Included entries follow attribute rules,
with boolean `aria-*` values converted to binary text.
""".
-type attribute_entry() :: {name(), attribute_value()} | {name(), attribute_value(), boolean()}.
-doc """
Invalid-input location, from root to value.

Child/class indices start at 1. `[]`: root/helper input; `tag`: tag name;
`document`: document root; `{attribute, Name}`: lowercase binary attribute name.
Invalid attribute names point to the containing element.
""".
-type path() :: [document | {child, pos_integer()} | {attribute, binary()} |
                 {class, pos_integer()} | tag].

-doc """
Join included nonempty class groups with one space into a UTF-8 binary.

Accepts a proper flat list of binaries and `{Binary, Boolean}` pairs. `false`
skips value validation. Preserves order, duplicates, and internal whitespace
without splitting or escaping. Reuse the result as another class group or a
`class` attribute (`render/1` escapes it). Empty input returns `~""`.

```erlang
zev_html:classes([~"button", {~"busy", true}, {~"hidden", false}]).
%% => ~"button busy"
```

Errors: `invalid_classes` for malformed lists, `invalid_class` for invalid
included entries, `invalid_utf8` or `incomplete_utf8` for encoding. Paths use
1-based class indices.
""".
-spec classes([class_entry()]) -> binary().
classes(Entries) ->
    iolist_to_binary(lists:join(~" ", class_entries(Entries, 1, []))).

class_entries([], _Index, Acc) -> lists:reverse(Acc);
class_entries([{_Value, false} | Rest], Index, Acc) -> class_entries(Rest, Index + 1, Acc);
class_entries([Value | Rest], Index, Acc) ->
    Path = [{class, Index}],
    Text = case Value of
        Binary when is_binary(Binary) -> utf8(Binary, Path);
        {Binary, true} when is_binary(Binary) -> utf8(Binary, Path);
        _ -> invalid(invalid_class, Path)
    end,
    Next = case Text of ~"" -> Acc; _ -> [Text | Acc] end,
    class_entries(Rest, Index + 1, Next);
class_entries(_, Index, _Acc) -> invalid(invalid_classes, [{class, Index}]).

-doc """
Build an ordinary attribute map from pairs and conditional triples.

Accepts a proper list of `{Name, Value}` and `{Name, Value, Boolean}`.
`false` triples skip validation. Included names become lowercase binary keys;
`undefined` and false HTML presence attributes are omitted. Duplicate selected
names raise `{duplicate_attribute, Name}`, even for omitted values. Mutually
exclusive triples may share a name.

Only `aria-*` booleans become `~"true"`/`~"false"`; binary states such as
`~"mixed"` remain text. No ARIA vocabulary/role validation. Data attributes
require binaries. Direct `element/3` maps do not convert ARIA booleans.

```erlang
zev_html:attrs([{disabled, false}, {~"aria-expanded", false},
                {title, ~"Help", true}]).
%% => #{~"aria-expanded" => ~"false", ~"title" => ~"Help"}
```

Empty input returns `#{}`. Invalid lists/conditions raise `invalid_attributes`;
selected names, values, and UTF-8 use the module's attribute errors.
`render/1` performs escaping.
""".
-spec attrs([attribute_entry()]) -> attributes().
attrs(Entries) -> maps:from_list(pair_attributes(attribute_entries(Entries), [])).

attribute_entries([]) -> [];
attribute_entries([{_Key, _Value, false} | Rest]) -> attribute_entries(Rest);
attribute_entries([{Key, Value, true} | Rest]) -> attribute_entries([{Key, Value} | Rest]);
attribute_entries([{Key, Value} | Rest]) ->
    Name = attribute_name(Key, []),
    Text = case {Name, Value} of
        {<<"aria-", _/binary>>, Flag} when is_boolean(Flag) -> atom_to_binary(Flag);
        _ -> Value
    end,
    [{Name, Text} | attribute_entries(Rest)];
attribute_entries(_) -> invalid(invalid_attributes, []).

-doc "Construct an element without attributes; equivalent to `element(Tag, #{}, Children)`. See `element/3` for validation and child rules.".
-spec element(name(), children()) -> tree().
element(Tag, Children) -> element(Tag, #{}, Children).

-doc """
Construct an element from a tag name, attribute map, and children.

See `name()`, `attributes()`, and `children()`: attributes sort by lowercase
name and reject collisions; implicit text is UTF-8 binary, while Unicode
character lists require `text/1`. Construction does not escape HTML.

Void elements require `[]` children or raise `{void_children, Tag}`. Invalid
names, attributes, child values or UTF-8 raise the module's errors. Existing
child nodes stay as supplied. Use `normalize/1` or `render/1` to check their
contents, including hand-built tuples, text rules and unsupported elements.
""".
-spec element(name(), attributes(), children()) -> tree().
element(Tag, Attributes, Children) ->
    Name = name(Tag, [tag]),
    Attrs = map_attributes(Attributes, []),
    Nodes = children(Children, [], build),
    check_void(Name, Nodes, []),
    {element, Name, Attrs, Nodes}.

-doc "Construct a recognized void element without attributes; equivalent to `void(Tag, #{})`. See `void/2`.".
-spec void(name()) -> tree().
void(Tag) -> void(Tag, #{}).

-doc """
Construct a recognized void element, such as `br`, `img`, or `input`.

Validates names/attributes as `element/3`, without children. Non-void names
raise `{not_void, LowercaseTag}`. Renders only an opening tag, such as `<br>`.
""".
-spec void(name(), attributes()) -> tree().
void(Tag, Attributes) ->
    Name = name(Tag, [tag]),
    case zev_html_tags:void(Name) of
        true -> element(Name, Attributes, []);
        false -> invalid({not_void, Name}, [])
    end.

-doc """
Convert Unicode character data into an ordinary text node.

Accepts UTF-8 binaries and nested Unicode code-point/binary lists, including
`"Hello"`. `text([16#1f98a, 32, ~"東京"])` produces `🦊 東京`. Retains CR, LF,
and NUL for `normalize/1`; `render/1` escapes according to the parent.

Errors with path `[]`: `invalid_text` for input types, `invalid_utf8` or
`incomplete_utf8` for Unicode.
""".
-spec text(unicode:chardata()) -> tree().
text(Value) -> {text, unicode_binary(Value, [], invalid_text)}.

-doc """
Insert trusted UTF-8 markup verbatim from byte iodata.

Validates UTF-8 and returns a raw node. List integers are bytes; encode
non-ASCII Unicode character lists first. Normalization/rendering preserve all
bytes, including CR/LF and NUL, without escaping or sanitization. Use only
application-trusted markup.

Errors with path `[]`: `invalid_raw` for iodata, `invalid_utf8` or
`incomplete_utf8` for encoding. Text-only parents (`title`, `textarea`, `script`,
etc.) reject raw nodes.
""".
-spec raw(iodata()) -> tree().
raw(Value) ->
    Binary = try iolist_to_binary(Value)
             catch error:badarg -> invalid(invalid_raw, []) end,
    {raw, utf8(Binary, [])}.

-doc """
Group children without adding an HTML element.

Validates children as `element/3`; documents cannot nest. `normalize/1` flattens
child fragments and merges adjacent text, preserving a root fragment.
`fragment([])` is empty.
""".
-spec fragment(children()) -> tree().
fragment(Children) -> {fragment, children(Children, [], build)}.

-doc """
Wrap exactly one explicit `html` element as a document root.

Flattens lists/fragments before counting; empty text still counts at this
construction-time check. Infers no `html`, `head`, or `body` elements.
Other root content raises `invalid_document`; a child document raises
`nested_document`. Renders `<!doctype html>` immediately before the element.
""".
-spec document(children()) -> tree().
document(Children) ->
    Nodes = flatten_fragments(children(Children, [], document)),
    case Nodes of
        [{element, ~"html", _, _} = Html] -> {document, Html};
        _ -> invalid(invalid_document, [])
    end.

-doc """
Validate the complete input and return an idempotently normalized tree.

Checks hand-built tuples and constructor output; accepts documents only at the
root. Flattens child fragments, merges adjacent text across them, removes empty
text, and lowercases names. Ordinary text/attributes convert CR/CRLF to LF and
NUL to U+FFFD. Preserves raw bytes and root fragments. Text merges before
line-ending conversion, including CR/LF split across children.

`title`, `textarea`, `script`, `style`, `iframe`, `noembed`, `noframes`, and
`xmp` permit only text children after flattening. Raw-text parents reject their
own ASCII-insensitive closing-tag openings followed by HTML whitespace, `/`,
`>`, or payload end; scripts also reject `<!--` and matching `<script` openings.
These checks span adjacent text. `plaintext`, `noscript`, `svg`, and `math`
raise `{unsupported_element, Tag}`.

Raises the module's structured errors. Does not escape text or sanitize markup.
""".
-spec normalize(children()) -> tree().
normalize(Tree) ->
    Normalized = normalize_node(coerce(Tree, [], root)),
    validate(Normalized, []),
    Normalized.

-doc """
Normalize and validate the complete input, then return UTF-8 HTML iodata.

Runs all `normalize/1` checks, raising its errors before returning. Escapes
`&`, `<`, `>` in ordinary text and additionally `"` in attributes. Existing
entities are escaped again; supply ordinary text. Emits raw nodes verbatim and
checked script/style/other supported raw-text payloads without escaping.

Void elements omit closing tags; documents start with `<!doctype html>`.
Doubles a leading LF in `pre`, `textarea`, or `listing` to offset HTML parser
newline removal. Use `iolist_to_binary/1` for a flat binary.
""".
-spec render(children()) -> iodata().
render(Tree) ->
    try
        case Tree of
            {document, {element, ~"html", _, _} = Html} -> [~"<!doctype html>", emit(Html)];
            _ -> emit(Tree)
        end
    catch
        %% Only the complete normalizer decides error precedence and paths.
        throw:normalize -> serialize(normalize(Tree));
        error:{invalid_html, _, _} -> serialize(normalize(Tree))
    end.

%% Constructors reuse finished nodes. A document still needs to look
%% through fragments to count its roots. Only normalization checks inside
%% every node, including tuples supplied directly by the caller.
coerce({element, Tag, Attrs, Kids} = Node, _, build)
        when (is_binary(Tag) orelse is_atom(Tag)), is_list(Attrs), is_list(Kids) -> Node;
coerce({fragment, Kids} = Node, _, build) when is_list(Kids) -> Node;
coerce({text, Text} = Node, _, build) when is_binary(Text) -> Node;
coerce({raw, Raw} = Node, _, build) when is_binary(Raw) -> Node;
coerce({element, ~"html", Attrs, Kids} = Node, _, document)
        when is_list(Attrs), is_list(Kids) -> Node;
coerce({fragment, Content}, Path, document) -> {fragment, children(Content, Path, document)};
coerce(Binary, Path, _) when is_binary(Binary) -> {text, utf8(Binary, Path)};
coerce({text, Binary}, Path, _) -> {text, utf8(Binary, Path)};
coerce({raw, Binary}, Path, _) -> {raw, utf8(Binary, Path)};
coerce({fragment, Content}, Path, _) -> {fragment, children(Content, Path, check)};
coerce({element, Tag, Attributes, Content}, Path, _) ->
    Name = name(Tag, [tag | Path]),
    Attrs = pair_attributes(Attributes, Path),
    Nodes = children(Content, Path, check),
    check_void(Name, Nodes, Path),
    {element, Name, Attrs, Nodes};
coerce({document, Html}, Path, root) ->
    case coerce(Html, [document | Path], check) of
        {element, ~"html", _, _} = Node -> {document, Node};
        _ -> invalid(invalid_document, Path)
    end;
coerce({document, _}, Path, _) -> invalid(nested_document, Path);
coerce(List, Path, _) when is_list(List) -> {fragment, children(List, Path, check)};
coerce(_, Path, _) -> invalid(invalid_child, Path).

children([], _, _) -> [];
children(List, Path, Mode) when is_list(List) ->
    lists:reverse(child_list(List, Path, 1, Mode, []));
children(Content, Path, Mode) -> [coerce(Content, [{child, 1} | Path], Mode)].

child_list([], _, _, _, Acc) -> Acc;
child_list([Value | Rest], Path, Index, Mode, Acc) ->
    ChildPath = [{child, Index} | Path],
    case Value of
        N when is_integer(N) -> invalid(implicit_charlist, ChildPath);
        List when is_list(List) ->
            Nodes = child_list(List, ChildPath, 1, Mode, Acc),
            child_list(Rest, Path, Index + 1, Mode, Nodes);
        _ ->
            Node = coerce(Value, ChildPath, Mode),
            child_list(Rest, Path, Index + 1, Mode, [Node | Acc])
    end;
child_list(_, Path, Index, _, _) -> invalid(improper_children, [{child, Index} | Path]).

name(Atom, Path) when is_atom(Atom) -> name(atom_to_binary(Atom, utf8), Path);
name(Binary, Path) when is_binary(Binary) ->
    case canonical(Binary) of
        true -> Binary;
        false ->
            Lower = ascii_lower(Binary),
            canonical(Lower) orelse invalid(invalid_name, Path),
            Lower
    end;
name(_, Path) -> invalid(invalid_name, Path).

canonical(<<First, Rest/binary>>) when First >= $a, First =< $z -> valid_name_tail(Rest);
canonical(_) -> false.

valid_name_tail(<<>>) -> true;
valid_name_tail(<<C, Rest/binary>>) when C >= $a, C =< $z; C >= $0, C =< $9;
                                        C =:= $-; C =:= $_; C =:= $:; C =:= $. ->
    valid_name_tail(Rest);
valid_name_tail(_) -> false.

ascii_lower(Binary) ->
    << <<(case C of N when N >= $A, N =< $Z -> N + 32; _ -> C end)>>
       || <<C>> <= Binary >>.

map_attributes(Map, _) when map_size(Map) =:= 0 -> [];
map_attributes(Map, Path) when is_map(Map) ->
    lists:sort(pair_attributes(maps:to_list(Map), Path));
map_attributes(_, Path) -> invalid(invalid_attributes, Path).

pair_attributes(List, Path) when is_list(List) ->
    pair_attributes(List, Path, #{}, []);
pair_attributes(_, Path) -> invalid(invalid_attributes, Path).

pair_attributes([], _Path, _Seen, Acc) -> lists:reverse(Acc);
pair_attributes([{Key, Value} | Rest], Path, Seen, Acc) ->
    Name = attribute_name(Key, Path),
    AttributePath = [{attribute, Name} | Path],
    case maps:is_key(Name, Seen) of
        true -> invalid({duplicate_attribute, Name}, AttributePath);
        false -> ok
    end,
    Next = case attribute_value(Name, Value, AttributePath) of
        omit -> Acc;
        Present -> [{Name, Present} | Acc]
    end,
    pair_attributes(Rest, Path, Seen#{Name => true}, Next);
pair_attributes(_, Path, _Seen, _Acc) -> invalid(invalid_attributes, Path).

attribute_name(Key, Path) ->
    try name(Key, Path)
    catch error:{invalid_html, invalid_name, _} -> invalid(invalid_attribute_name, Path) end.

attribute_value(_Name, undefined, _Path) -> omit;
attribute_value(_Name, Binary, Path) when is_binary(Binary) -> utf8(Binary, Path);
attribute_value(Name, Value, Path) when is_boolean(Value) ->
    case zev_html_tags:boolean(Name) of
        true when Value -> true;
        true -> omit;
        false -> invalid({invalid_boolean_attribute, Name}, Path)
    end;
attribute_value(Name, _Value, Path) -> invalid({invalid_attribute_value, Name}, Path).

unicode_binary(Value, Path, BadType) ->
    try unicode:characters_to_binary(Value) of
        Binary when is_binary(Binary) -> Binary;
        {error, _, _} -> invalid(invalid_utf8, Path);
        {incomplete, _, _} -> invalid(incomplete_utf8, Path)
    catch error:badarg -> invalid(BadType, Path) end.

utf8(Binary, Path) when is_binary(Binary) -> unicode_binary(Binary, Path, invalid_utf8);
utf8(_, Path) -> invalid(invalid_utf8, Path).

check_void(Tag, Children, Path) ->
    case zev_html_tags:void(Tag) andalso Children =/= [] of
        true -> invalid({void_children, Tag}, Path);
        false -> ok
    end.

normalize_node({text, <<>>}) -> {fragment, []};
normalize_node({text, Text}) -> {text, normalize_text(Text)};
normalize_node({raw, _} = Raw) -> Raw;
normalize_node({fragment, Children}) -> {fragment, normalize_children(Children)};
normalize_node({document, Html}) -> {document, normalize_node(Html)};
normalize_node({element, Tag, Attributes, Children}) ->
    Attrs = [{Name, case Value of true -> true; _ -> normalize_text(Value) end}
             || {Name, Value} <- Attributes],
    {element, Tag, Attrs, normalize_children(Children)}.

%% Merge unmodified adjacent text first, including across transparent groups.
%% This preserves a CR/LF pair split between independently built components.
normalize_children(Children) ->
    merge_text(flatten_fragments(Children), [], []).

flatten_fragments(Children) -> lists:reverse(flatten_fragments(Children, [])).
flatten_fragments([], Acc) -> Acc;
flatten_fragments([{fragment, Inner} | Rest], Acc) ->
    flatten_fragments(Rest, flatten_fragments(Inner, Acc));
flatten_fragments([Node | Rest], Acc) -> flatten_fragments(Rest, [Node | Acc]).

merge_text([], Text, Acc) -> lists:reverse(flush_text(Text, Acc));
merge_text([{text, Binary} | Rest], Text, Acc) -> merge_text(Rest, [Binary | Text], Acc);
merge_text([Node | Rest], Text, Acc) ->
    merge_text(Rest, [], [normalize_node(Node) | flush_text(Text, Acc)]).

flush_text([], Acc) -> Acc;
flush_text(Text, Acc) ->
    case normalize_text(iolist_to_binary(lists:reverse(Text))) of
        <<>> -> Acc;
        Binary -> [{text, Binary} | Acc]
    end.

normalize_text(Binary) ->
    LF = binary:replace(Binary, ~"\r\n", ~"\n", [global]),
    CR = binary:replace(LF, ~"\r", ~"\n", [global]),
    binary:replace(CR, <<0>>, ~"�", [global]).

validate({element, Tag, _Attrs, Children}, Path) ->
    case zev_html_tags:text_mode(Tag) of
        unsupported -> invalid({unsupported_element, Tag}, Path);
        normal -> ok;
        Mode ->
            Payload = text_payload(Children, Tag, Path, 1, []),
            check_payload(Tag, Mode, Payload, Path)
    end,
    validate_children(Children, Path, 1);
validate({fragment, Children}, Path) -> validate_children(Children, Path, 1);
validate({document, Html}, Path) -> validate(Html, [document | Path]);
validate(_, _Path) -> ok.

validate_children([], _Path, _Index) -> ok;
validate_children([Node | Rest], Path, Index) ->
    validate(Node, [{child, Index} | Path]),
    validate_children(Rest, Path, Index + 1).

text_payload([], _Tag, _Path, _Index, Acc) -> iolist_to_binary(lists:reverse(Acc));
text_payload([{text, Text} | Rest], Tag, Path, Index, Acc) ->
    text_payload(Rest, Tag, Path, Index + 1, [Text | Acc]);
text_payload(_, Tag, Path, Index, _Acc) -> invalid({text_only, Tag}, [{child, Index} | Path]).

check_payload(_Tag, escaped, _Payload, _Path) -> ok;
check_payload(Tag, Mode, Payload, Path) ->
    Lower = ascii_lower(Payload),
    case tag_sequence(Lower, <<"</", Tag/binary>>) of
        true -> invalid({unsafe_raw_text, Tag, closing_tag}, Path);
        false -> ok
    end,
    case Mode of
        script ->
            case binary:match(Payload, ~"<!--") of
                nomatch -> ok;
                _ -> invalid({unsafe_raw_text, Tag, comment_open}, Path)
            end,
            case tag_sequence(Lower, ~"<script") of
                true -> invalid({unsafe_raw_text, Tag, opening_tag}, Path);
                false -> ok
            end;
        raw -> ok
    end.

tag_sequence(Payload, Token) ->
    case binary:match(Payload, Token) of
        nomatch -> false;
        {Start, Size} ->
            End = Start + Size,
            case Payload of
                <<_:End/binary>> -> true;
                <<_:End/binary, C, _/binary>> when C =:= 9; C =:= 10; C =:= 12;
                                                   C =:= 13; C =:= 32; C =:= $/; C =:= $> -> true;
                _ ->
                    Next = Start + 1,
                    tag_sequence(binary:part(Payload, Next, byte_size(Payload) - Next), Token)
            end
    end.

%% Emit ordinary nodes directly. Special elements need the normalized
%% contents of their own subtree (raw text hazards and leading newlines).
emit({element, Tag, Attrs, Kids} = Node) when is_list(Kids) ->
    canonical(Tag) orelse throw(normalize),
    case zev_html_tags:text_mode(Tag) =:= normal andalso not zev_html_tags:leading_lf(Tag) of
        true ->
            Open = [~"<", Tag, emit_attributes(Attrs, <<>>), ~">"],
            case zev_html_tags:void(Tag) of
                true when Kids =:= [] -> Open;
                true -> throw(normalize);
                false -> [Open, emit_list(Kids), ~"</", Tag, ~">"]
            end;
        false -> serialize(normalize(Node))
    end;
emit({text, Text}) when is_binary(Text) -> escape(Text, text);
emit({raw, Raw}) -> utf8(Raw, []);
emit({fragment, Kids}) when is_list(Kids) -> emit_list(Kids);
emit(Text) when is_binary(Text) -> escape(Text, text);
emit(List) when is_list(List) -> emit_list(List);
emit(_) -> throw(normalize).

emit_list([]) -> [];
emit_list([Head | Tail]) -> [emit(Head) | emit_list(Tail)];
emit_list(_) -> throw(normalize).

%% Constructors sort attributes. Strict ordering also rules out duplicates.
emit_attributes([], _) -> [];
emit_attributes([{Name, Value} = Pair | Rest], Previous) when Name > Previous ->
    canonical(Name) orelse throw(normalize),
    is_binary(Value) orelse (Value =:= true andalso zev_html_tags:boolean(Name)) orelse throw(normalize),
    [serialize_attribute(Pair) | emit_attributes(Rest, Name)];
emit_attributes(_, _) -> throw(normalize).

serialize({text, Text}) -> escape(Text, text);
serialize({raw, Raw}) -> Raw;
serialize({fragment, Children}) -> [serialize(Node) || Node <- Children];
serialize({document, Html}) -> [~"<!doctype html>", serialize(Html)];
serialize({element, Tag, Attributes, Children}) ->
    Opening = [~"<", Tag, [serialize_attribute(A) || A <- Attributes], ~">"],
    case zev_html_tags:void(Tag) of
        true -> Opening;
        false ->
            LeadingLF = case {zev_html_tags:leading_lf(Tag), Children} of
                {true, [{text, <<10, _/binary>>} | _]} -> ~"\n";
                _ -> <<>>
            end,
            Content = case zev_html_tags:text_mode(Tag) of
                raw -> [Text || {text, Text} <- Children];
                script -> [Text || {text, Text} <- Children];
                _ -> [serialize(Node) || Node <- Children]
            end,
            [Opening, LeadingLF, Content, ~"</", Tag, ~">"]
    end.

serialize_attribute({Name, true}) -> [~" ", Name];
serialize_attribute({Name, Value}) -> [~" ", Name, ~"=\"", escape(Value, attribute), ~"\""].

%% Verify UTF-8 while finding escapes. A CR and LF can meet across
%% fragments, so leave line ending conversion to the complete normalizer.
escape(Binary, Mode) -> scan(Binary, Binary, Mode, []).

scan(<<C, Rest/binary>>, Source, Mode, Acc) when C > $>, C < 128 ->
    scan(Rest, Source, Mode, Acc);
scan(<<C, Rest/binary>>, Source, Mode, Acc) when C < 128 ->
    case C of
        $& -> replace(Rest, Source, Mode, Acc, ~"&amp;");
        $< -> replace(Rest, Source, Mode, Acc, ~"&lt;");
        $> -> replace(Rest, Source, Mode, Acc, ~"&gt;");
        $" when Mode =:= attribute -> replace(Rest, Source, Mode, Acc, ~"&quot;");
        $\r -> throw(normalize);
        0 -> replace(Rest, Source, Mode, Acc, ~"�");
        _ -> scan(Rest, Source, Mode, Acc)
    end;
scan(<<_/utf8, Rest/binary>>, Source, Mode, Acc) -> scan(Rest, Source, Mode, Acc);
scan(<<>>, Source, _, []) -> Source;
scan(<<>>, Source, _, Acc) -> lists:reverse(Acc, [Source]);
scan(_, _, _, _) -> throw(normalize).

replace(Rest, Source, Mode, Acc, Escaped) ->
    Slice = binary:part(Source, 0, byte_size(Source) - byte_size(Rest) - 1),
    scan(Rest, Rest, Mode, [Escaped, Slice | Acc]).

%% Extend paths in constant time. Only errors need the root-first order.
invalid(Reason, Path) -> error({invalid_html, Reason, lists:reverse(Path)}).
