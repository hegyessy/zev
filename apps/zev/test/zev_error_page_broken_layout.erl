-module(zev_error_page_broken_layout).
-export([render/1]).
render(_) -> error({broken_layout, ~"private layout payload"}).
