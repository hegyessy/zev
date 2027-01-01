{erl_opts, [debug_info, warnings_as_errors]}.
{minimum_otp_vsn, "28"}.
{deps, [
    {zev, "~> 0.14.0"},
    {zev_cli, "~> 0.14.0"},
    {zev_dev, "~> 0.14.0"}
]}.
{shell, [{apps, [@@APP@@]}]}.
{eunit_opts, [verbose]}.
{relx, [
    {release, {@@APP@@, "0.1.0"}, [sasl, @@APP@@]},
    {vm_args, "config/vm.args"},
    {overlay, [{copy, "config/cookie.sh", "bin/hooks/cookie.sh"}]},
    {extended_start_script_hooks, [{pre_start, [{custom, "hooks/cookie.sh"}]}]},
    {dev_mode, false},
    {include_erts, true},
    {include_src, false}
]}.
{profiles, [{prod, [{erl_opts, [no_debug_info]}]}]}.
