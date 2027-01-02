# Documentation

**Application developers:** start with the [documentation website](https://hegyessy.github.io/zev-docs/).
It owns the guides for building with Ze'ev. To run a local copy at
[http://localhost:8080/](http://localhost:8080/), follow the [site README](site/README.md).
The same guides can be [exported for static hosting and GitHub Pages](site/README.md#export-for-static-hosting).
For a cumulative example, [start Fieldnotes](site/priv/views/docs/fieldnotes-start.md):
eight chapters grow one application through pages, live interaction, forms,
two resources, sessions, assets and packaging. The first chapter checks the
current CLI and matching dependencies; the short quickstart remains
[Your first app](site/priv/views/docs/getting-started.md).

**Contributors:** use [documentation maintenance](contributing/documentation.md)
for editing and checks, and [release preparation](contributing/releasing.md) for
publishing. Runnable applications are listed in the [example catalog](../examples/README.md).

## Where things belong

| Location | Purpose |
| --- | --- |
| `../apps/*/src/*.erl` | Native module, function, type, and callback API reference |
| `site/` | Developer guides, displayed code snippets, and the `zev_docs` website |
| `contributing/` | Instructions for maintaining and releasing Ze'ev |
| `design/` | Architecture decisions, contracts, and rationale |
| `releases/` | Compatibility links to historical release pages on the site |

Guides for building apps live only on the site; do not add Markdown copies here.
Public API contracts live in source `-moduledoc` and `-doc` attributes and travel
with compiled libraries. Public modules carry native documentation. See [native API documentation](contributing/documentation.md#maintain-native-api-documentation)
for authoring and verification.
The root README introduces Ze'ev; `CHANGELOG.md` records chronological changes.

## Planned guides

These site pages are reserved in the structure but stay unpublished until the
feature exists and has a tested walkthrough:

- Deployment: Railway
- Integrations: React

## Repository document map

The website's catalog owns its individual pages. This table classifies repository
documents outside that catalog.

| Repository document | Audience | Authoritative destination |
| --- | --- | --- |
| `releases/v0.1.0-alpha.4.md` | App developers reading historical notes | `/docs/release-alpha-4` |
| `releases/v0.1.0-alpha.5.md` | App developers reading historical notes | `/docs/release-alpha-5` |
| `releases/v0.1.0-alpha.6.md` | App developers reading historical notes | `/docs/release-alpha-6` |
| `releases/v0.1.0-alpha.7.md` | App developers reading historical notes | `/docs/release-alpha-7` |
| `releases/v0.1.0-alpha.8.md` | App developers reading release notes | `/docs/release-alpha-8` |
| `releases/v0.1.0-alpha.9.md` | App developers reading release notes | `/docs/release-alpha-9` |
| `releases/v0.1.0.md` | App developers reading release notes | `/docs/release-0-1-0` |
| `releases/v0.2.0.md` | App developers reading release notes | `/docs/release-0-2-0` |
| `releases/v0.3.0.md` | App developers reading release notes | `/docs/release-0-3-0` |
| `releases/v0.3.1.md` | App developers reading release notes | `/docs/release-0-3-1` |
| `releases/v0.4.0.md` | App developers reading release notes | `/docs/release-0-4-0` |
| `releases/v0.5.0.md` | App developers reading release notes | `/docs/release-0-5-0` |
| `releases/v0.6.0.md` | App developers reading release notes | `/docs/release-0-6-0` |
| `releases/v0.7.0.md` | App developers reading release notes | `/docs/release-0-7-0` |
| `releases/v0.8.0.md` | App developers reading release notes | `/docs/release-0-8-0` |
| `releases/v0.9.0.md` | App developers reading release notes | `/docs/release-0-9-0` |
| `releases/v0.10.0.md` | App developers reading release notes | `/docs/release-0-10-0` |
| `releases/v0.11.0.md` | App developers reading release notes | `/docs/release-0-11-0` |
| `releases/v0.11.1.md` | App developers reading release notes | `/docs/release-0-11-1` |
| `releases/v0.12.0.md` | App developers reading release notes | `/docs/release-0-12-0` |
| `releases/v0.13.0.md` | App developers reading release notes | `/docs/release-0-13-0` |
| `releases/v0.14.0.md` | App developers reading release notes | `/docs/release-0-14-0` |
| `releases/v0.15.0.md` | App developers reading release notes | `/docs/release-0-15-0` |
| `releases/v0.16.0.md` | App developers reading release notes | `/docs/release-0-16-0` |
| `design/server-sent-events.md` | Contributors | Experimental SSE API, user scenario, contract and deployment limits |
| `design/framework-conventions.md` | Contributors | Option errors, configuration and transport boundaries, and deliberate deferrals |
| `design/html.md` | Contributors | HTML composition, compiler diagnostics, tree and serializer contracts, and integration boundaries |
| `design/routing.md` | Contributors | Route inventories, and wildcard/path-generation follow-up design |
| `design/durable-sessions.md` | Contributors and operators | Durable session adapter, clocks, lifecycle, limits, and crash tests |
| `design/asset-manifest.md` | Contributors and operators | Manifest format and implementation status, with historical prototype evidence |
| `design/static-assets.md` | Contributors | Asset caching, compression, processing, and deployment scope proposal |
| `design/session-security.md` | Contributors and adapter implementers | Security design, contract, and pending work |
| `contributing/linux-verification.md` | Contributors | Opt-in local Linux container checks and architecture limits |
| `contributing/releasing.md` | Maintainers | Coordinated publishing procedure |
| `contributing/documentation.md` | Contributors | Guide editing and verification |
| `contributing/supabase-preview.md` | Contributors | Test unreleased Supabase starters and the coordinated release transition |
| `site/README.md` | Contributors | Run the documentation website |
| `README.md` | Contributors | This documentation map |

## Add or update a guide

Follow [documentation maintenance](contributing/documentation.md#add-or-update-a-guide).

## Verify the change

Use the [documentation checks](contributing/documentation.md#verify-the-change).
