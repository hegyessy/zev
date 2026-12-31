-module(zev_docs_layout).
-export([render/1]).

render(Ctx) -> zev_view:template(Ctx, <<"layouts/docs">>).
