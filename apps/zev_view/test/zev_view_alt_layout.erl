-module(zev_view_alt_layout).
-export([render/1]).
render(#{content := Content}) -> [<<"<alt>">>, zev_view:content(Content), <<"</alt>">>].
