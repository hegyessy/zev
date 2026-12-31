-module(@@PATHS@@).
-moduledoc """
Application-owned @@NAME@@ route declarations and URLs.

Change `collection/0` to move this resource's routes, links, forms, and redirects.
Pass the positive integer primary key to each record URL helper.
Construction does not check whether a method or action is registered.
""".
-compile(warn_missing_doc).
-export([collection/0, pattern/1, index/0, new/0, show/1, edit/1, delete/1]).

-doc "The resource's literal collection address, without a trailing slash.".
collection() -> ~"@@PATH@@".

-doc "Unencoded declarations for route registration; keep parameter names intact.".
pattern(index) -> collection();
pattern(new) -> zev_router:prefix(collection(), ~"/new");
pattern(show) -> zev_router:prefix(collection(), ~"/:id");
pattern(edit) -> zev_router:prefix(collection(), ~"/:id/edit");
pattern(delete) -> zev_router:prefix(collection(), ~"/:id/delete").

-doc "URL for the collection; also the POST create address.".
index() -> zev_router:path(pattern(index), #{}).
-doc "URL for the new-record form.".
new() -> zev_router:path(pattern(new), #{}).
-doc "Record URL; also the POST update address. Pass the integer ID.".
show(Id) -> zev_router:path(pattern(show), params(Id)).
-doc "URL for the edit form. Pass the integer ID.".
edit(Id) -> zev_router:path(pattern(edit), params(Id)).
-doc "POST deletion URL; available as an endpoint only with --with-delete.".
delete(Id) -> zev_router:path(pattern(delete), params(Id)).

params(Id) when is_integer(Id), Id > 0, Id < 1 bsl 63 ->
    #{~"id" => integer_to_binary(Id)}.
