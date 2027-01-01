# Framework conventions

This contributor note records the agreed boundaries and deferred work. Current
application instructions live in the [configuration guide](../site/priv/views/docs/configuration.mustache).

## Argument order

For key lookups, put the key before the context and any default last,
as in `zev_session:get(Key, Ctx, Default)`. Response decorators take the
response last, as in `zev_http:header(Name, Value, Response)`. Rendering
starts with the context, as in `zev_view:template(Ctx, Name)`. Keep existing
public argument order when extending an API.

## Option errors

HTTP-dependent libraries use `{invalid_option, Scope, Key, Reason}` for malformed
options. `zev_options` supplies allowed-key, required-key, and predicate checks.
Unknown keys normally use `Key = options` and `Reason = {unknown_keys, Keys}`;
the key list is sorted. Supabase setup and live components use the fixed
`unknown_keys` reason, omitting key names that could themselves contain secrets.
Missing keys use `required`. Invalid values use a description of the
expected form, never the supplied value. Helpers use ordinary `error/1`, retaining
the function arity in exception frames without supplied argument values.

Keys belong to application configuration. Do not put credentials in key names.
Request diagnostics use fixed explanations and hints rather than copying scope,
key, reason, or exception arguments into logs. File, callback, and application
domain errors retain their own contracts; this is not a rewrite of all errors.

Independent libraries such as `zev_store` keep local validation and do not depend
on `zev_http` merely to share these helpers.

## Configuration and transport

Configuration applies defaults, app settings, PORT, and explicit overrides in
that order. An explicit port bypasses parsing PORT; a blank PORT is an unset
one, and whitespace around its number is ignored. View/static maps merge by
key; `false` disables them, and a later map restores defaults. Renderer maps merge
by alias, replacing each registration as a whole. Middleware lists and session
options are replaced. Keep this explicit merge until a concrete use case warrants
another policy. Canonical executable examples on the configuration page cover
re-enabling defaults and registration replacement.

Listener binding, shutdown, and address inspection belong to `zev_cowboy`.
The bundle owns its `{zev, Module}` listener names and uses `zev_cowboy:addr/1` to
inspect the actual binding. The streaming adapter is also transport-specific.

## Response validation

Keep checking the whole response in `zev_http:header/3`. It catches an invalid
hand-built response as soon as middleware adds a header. Scan header names and
values as binaries so each check avoids allocating byte lists. Keep the final
web response check even when the handler uses the constructors.

A page profile compared the routing
guide and a session-backed form. Checking only the new header saved too little
on either page to justify moving errors to a later call.

## Deliberate deferrals

- **Response effects:** `zev_session` metadata is a session-only contract. Session
  middleware consumes it, views permit that key, and the web layer rejects
  unconsumed effects before transport. A generic effects API needs a second real
  consumer and concrete rules for ownership, consumption, and rejection.
- **Development watcher:** keep the coordinator's explicit transitions and OTP
  lifecycle. Existing race, recovery, and cleanup tests protect the behavior.
  Extract a boundary when another integration demonstrates that it simplifies
  coordination; line count alone does not establish one.
