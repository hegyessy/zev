{application, @@APP@@, [
    {description, "@@APP@@ web application"},
    {vsn, "0.1.0"},
    {modules, []},
    {registered, []},
    {applications, [kernel, stdlib, zev]},
    {mod, {zev_application, @@APP@@}}
]}.
