A component is a reusable piece of a page, such as a card, badge or navigation bar. In a Mustache template, include another template as a partial with `{{> components/member_card}}`. When Erlang code needs to supply explicit inputs, render a fragment instead.

## Add it {#add}

Start with the [gardeners page](/docs/views#module) in `fieldnotes/`. Create `priv/views/components/` and add two files. The card shows one member and includes the badge for that member's availability.

@snippet member_card "priv/views/components/member_card.mustache"

@snippet member_badge "priv/views/components/member_badge.mustache"

## Use it {#use}

Replace the team template with the following list. The name in `{{> components/member_card}}` is relative to `priv/views/`, even when one component includes another. Inside a repeating section, the component sees the current item.

@snippet team_template "priv/views/team.mustache"

At `/teams/gardeners`, expect one card per member. Ada’s badge says “Happy to help” and Sam’s says “Busy growing”. The same card works anywhere the current value has a `name`, `role` and `available`. To feature one person on another page, prepare `data.featured` with those fields and open a section on it.

@snippet featured_template "Another page's template"

For explicit inputs, render a **fragment** from Erlang. Save the example above as `priv/views/featured.mustache`. In `render/1`, use `Card = zev_view:fragment(Ctx, ~"featured", #{featured => Member}, #{})`, where `Member` is one member map. The supplied map replaces the fragment's `data`. Pass `Card` to the enclosing template as `data.card`. Double braces such as `{{data.card}}` insert the rendered HTML unchanged.

If you already build part of the page with Erlang element macros, you can [use that HTML tree as a fragment](/docs/html#handler) in a Mustache template.

## Limits {#limits}

Because a component inherits the values around it, a field it expects but does not find is looked up in the enclosing sections rather than left blank. Supply every field, or use a full path such as `state.site.name`. A missing component fails when templates load, with the file named in the error. Fragments apply no layout and register no scripts or styles of their own.

## Go further {#next}

- [Fieldnotes: pages and shared HTML](/docs/fieldnotes-pages) reuses the member card across pages.
- [Templates](/docs/templates) covers sections, escaping and the values a template can see.
- [Layouts](/docs/layouts) uses components for a shared header and footer.
- [Markdown](/docs/markdown) shows a fragment placing a rendered article inside a card.
