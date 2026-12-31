Give the gardeners a directory page and a shared header and footer. Continue in the `fieldnotes/` app from [Start Fieldnotes](/docs/fieldnotes-start), with the server stopped. All commands run from that folder.

## Add the gardeners page {#page}

@snippet team_generate "Terminal · fieldnotes/" terminal

This adds `/teams/:slug` to `src/fieldnotes.erl`. For `/teams/gardeners`, the `slug` parameter is `gardeners`. Replace the generated page, template and test below.

@snippet team_page "src/fieldnotes_team_page.erl"

@snippet team_basic_template "priv/views/team.mustache"

@snippet team_tests "test/fieldnotes_team_page_tests.erl"

The test calls the app directly without starting a server. It sets `sessions => false` so it can still run without a session store after the next chapter.

The page returns a map describing one team. Mustache's `#` section visits each member in the list. Inside it, `{{name}}` means that member's name. An unknown slug returns 404 with the text “Team not found”.

Run `bin/zev test`. Expect passing tests for the existing greeting and the new team page.

## Reuse a member card {#components}

Create `priv/views/components/` and add two files for the card and its badge.

@snippet member_card "priv/views/components/member_card.mustache"

@snippet member_badge "priv/views/components/member_badge.mustache"

Replace the team template to use the card for each member.

@snippet team_template "priv/views/team.mustache"

`{{> components/member_card}}` includes another template, called a **partial**. The card includes the badge in turn. Each card receives the current member's name, role and availability. Supply all three values. If a member lacks `name`, Mustache can fall back to the team's name.

## Share the page frame {#layout}

Create a module to prepare the site name and tagline on every request.

@snippet team_state "src/fieldnotes_site.erl"

In `src/fieldnotes.erl`, replace only `config/0`. Keep the routes generated so far.

@snippet team_config "src/fieldnotes.erl · config/0"

The **middleware** function `context/2` adds the site details to `state.site` and calls `Next` to continue the request. The card can now display “Part of Fieldnotes”. Create the header and footer in the same components folder.

@snippet site_header "priv/views/components/site_header.mustache"

@snippet site_footer "priv/views/components/site_footer.mustache"

In `priv/views/layouts/site.mustache`, keep the generated `<head>` and replace the whole `<body>...</body>` section.

@snippet layout_body "priv/views/layouts/site.mustache · body"

The layout surrounds each page once. Keep the existing `{{{head}}}` slot once inside `<head>` and `{{{content}}}` once inside `<main>`. Later chapters need both.

## Check the shared result {#check}

Run `bin/zev test`, then `bin/zev server --port 4000`. Visit [the gardeners](http://127.0.0.1:4000/teams/gardeners). Expect Ada and Sam, their different availability badges, “Part of Fieldnotes” on both cards, and the shared header and footer. The home and hello pages have the same frame. `/teams/unknown` returns 404.

Stop with `q().`. Continue with [A live greeting](/docs/fieldnotes-live). The [Templates](/docs/templates), [Components](/docs/components), [Shared layouts](/docs/layouts) and [Middleware](/docs/middleware) concept pages explain each part separately.
