# Working on Ze'ev

## Framework philosophy

- An abstraction should be the most natural expression of the language, just simpler.
- Strong opinions, loosely held.
- Build small, composable libraries with clear responsibilities and minimal
  dependencies. Keep them independently usable; the `zev` bundle assembles them.
- Prefer ordinary Erlang functions, explicit data flow, and familiar OTP
  lifecycle conventions. Useful defaults should remain understandable and replaceable.
- Judge abstractions by how much they simplify real application code as it grows.
  Start from concrete use cases; simplify before adding another layer or option.

## Text literals

- All packages require OTP 28+. Declare that minimum in each standalone
  package's `rebar.config`, and verify changes on OTP 28.
- Prefer `~"text"` for new UTF-8 binary text when it reads more clearly. Keep
  existing short literals unless the surrounding code benefits from changing them.
- Use `~B` for verbatim binary content and `~S` for verbatim character lists,
  especially regular expressions. Choose a delimiter absent from the content;
  keep the existing `re` options and value type.
- Use triple quotes for substantial embedded documents: `~"""` produces a
  UTF-8 binary and plain `"""` a character list. Preserve indentation, line
  endings, and any required trailing newline; these forms are verbatim.
- Keep bit syntax for raw bytes, mixed segments, and binary prefix patterns.
  Sigils always encode binary text as UTF-8. Keep ordinary strings for list
  operations and adjacent-string concatenation.

## Documentation

- Write for someone new to both Ze'ev and Erlang. Name the file or working
  directory, and show complete steps with expected results.
- Teach through real-world scenarios and practical examples. Choose the example
  format that best explains the topic.
- Use technical terms when needed, with a plain-language explainer. Keep advanced
  topics accessible, using context and worked examples to build understanding.
- Developer guides belong in `docs/site/`. Tutorial files are the tested
  canonical examples, shared by documentation and tests; concept-page snippets
  are illustrative and need no test. Preserve historical release notes.
  Follow the [documentation map](docs/README.md) and
  [maintenance guide](docs/contributing/documentation.md).
- Public API reference belongs in native `-moduledoc` and `-doc` attributes
  beside the implementation. Keep public modules covered by
  `-compile(warn_missing_doc)`, document new public APIs there, and verify the
  compiled documentation on OTP 28. Mark internal modules and exported hooks
  explicitly with `-moduledoc false` and `-doc false`.

## Changes and validation

- Test locally on OTP 28. GitHub CI is deferred until the project needs it;
  do not add or enable hosted workflows unless explicitly requested.
- Keep changes focused and simplify before review. Test observable behavior and
  package boundaries; document compatibility changes even during alpha.
- Use `rebar.config` for runtime/build requirements. Run relevant EUnit and
  integration checks; dependency, scaffolding, or packaging changes need
  `escript scripts/test_distribution --integration`. Verify affected libraries
  in standalone consumers, not only the shared checkout.
- Follow the documentation guide's checks for guide changes. Report what was
  verified and any remaining limitations.

## Pull requests

- Lead titles and descriptions with the developer or user story: the concrete
  problem, resulting experience, and benefit. Explain implementation choices
  as supporting detail, followed by validation and limitations.
- For changes to interface components, attach screenshots of the rendered
  result. Show desktop and narrow layouts, relevant states, and before/after
  comparisons for visual changes.

## Releases

- Packages release together; `apps/zev/src/zev.app.src` owns the version.
  Record user-facing changes under `CHANGELOG.md` → `Unreleased`.
- Give each PR exactly one `release:fix`, `release:feature`, `release:breaking`,
  or `release:internal` label using the
  [release-impact policy](docs/contributing/releasing.md#classify-a-pull-request).
- Run `escript scripts/release prepare` locally and review its release PR.
  Omit the version for automatic selection from reviewed PR labels. Validate
  locally before merging; merging does not publish anything. Publication and
  tested Homebrew and standalone-example updates use explicit local commands
  from the release procedure.
- Tags are immutable. Resume interrupted releases with the original release PR
  number. A CLI upgrade does not upgrade existing applications' dependencies.
  Follow the [release procedure](docs/contributing/releasing.md) for details.
