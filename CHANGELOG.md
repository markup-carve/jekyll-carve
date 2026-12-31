# Changelog

Notable changes to `jekyll-carve`.

Rendering is done by the Carve engine (`carve-lang`, the magnus binding over
carve-rs), so an engine change can alter output with no plugin diff. Engine
moves therefore get an entry of their own.

## [Unreleased]

## [0.2.3] - 2026-12-31

Incremental builds pick up changed settings, symbol files and includes, and excerpts resolve their includes against their own post.

### Breaking

- `carve.includes` takes `true` or `false` only, and with includes on, `carve.include_root` takes an absolute path only. A quoted `"true"` or `"false"` or an empty root now stops the build; write the boolean, and remove an empty `include_root` (#90).

### Fixes

- Incremental builds render a page again when a `carve` setting, a file named in `carve.symbols` or a setting changed by a plugin hook differs from the last build, also on pages in another format that show a Carve excerpt (#92, #94).
- Incremental builds render Carve pages again after an upgrade of carve-lang or of this plugin (#96).
- After a failed build, such as one stopped by `carve.lint: strict`, the next incremental build renders every page again instead of passing with old output (#82).
- With several destinations, each one follows its own include and layout changes (#82).
- A page is no longer rebuilt for an include it dropped when that file only looks like its layout and Jekyll reads no layout from it (#87).
- An excerpt shown on another page resolves its includes against the post it comes from, and each page showing it is rebuilt when an included file changes (#91).
- Strict lint checks the complete post once and no longer fails on an excerpt that links to a heading below the cut (#91).
- `carve.cite` in `carve.extensions` renders citations as links with numbers and `::: references` as a reference list (#88).
- With includes on, an error about an extension or a symbol file names that option instead of `carve.include_root` (#88).
- `carve.lint_rules` can still turn off findings such as `include-no-resolver` with carve-lang 0.2.4, which refuses those ids in its own rule list (#96).
- The gem contains the `docs/` files its README links to (#96).

### Improvements

- With carve-lang 0.2.4, `carve.lint` reports a Markdown `|---|` line in a table, which stops a build with `lint: strict`. Mark the header cells with `|=` and delete the line (#97).
- With carve-lang 0.2.4, a page reads at most 1,000 includes, refused ones counted too, and `carve.tableChart` in `carve.extensions` adds chart data to tables with `{chart=bar}`, `line` or `pie` (#97).
- Lint is faster on pages with many findings: 8,000 findings take 0.4 instead of 1.0 seconds (#89).

## [0.2.2] - 2026-12-19

Jekyll pages lint with the carve-lang 0.2.3 engine, and sites can turn single lint rules on or off (#63).

### Fixes

- Include lint findings that only the lint pass reports, such as `include-attributes-unused`, are logged instead of only counted toward `strict` (#63).
- With `carve.includes` on, page builds no longer stop with "include root and source path must be absolute"; pages, posts and collection documents resolve against the site source (#65).
- Incremental builds no longer crash on an include cycle, rebuild a page once after an included file is deleted instead of on every build, and drop watches on includes a page no longer uses, also when an include is named like a layout, unless the include may still affect a requested layout (#67, #69, #72, #76, #79, #84).

### Improvements

- `carve.lint_rules` turns single lint rules on or off. carve-lang 0.2.3 makes eight style rules opt-in, including `heading-marker-mixed`; list one to report it again (#63).
- `carve.lint_platforms` names the platforms, such as `github`, that the platform reference rules check (#63).
- The development suite and CI measure carve-lang 0.2.3 (#63).

## [0.2.1] - 2026-12-12

Jekyll pages render through the published carve-lang 0.2.1 Ruby gem (#60).

### Fixes

- `<=>` remains text, and the six long-arrow spellings render as arrows.
- Require the 0.2.1 engine line for the updated AST 3.0 contract (#60).

### Improvements

- README badges and a shorter license section (#58, #59).


## [0.2.0] - 2026-12-04

jekyll-carve renders through Carve 0.2 and needs carve-lang 0.2. The 0.1
extension names map to the 0.2 standard extensions.

### Breaking

- Port to Carve 0.2: pages render and lint through the carve-lang 0.2
  binding, and the plugin requires carve-lang `>= 0.2.0, < 0.3.0`. HTML
  follows 0.2 (see the spec's `UPGRADING.md`) (#42, #43).
- Raw HTML is escaped by default; the new `carve.raw_html: true` emits it
  verbatim (#42).
- Needs Ruby 3.2 or newer, as carve-lang 0.2 does (#53).
- `carve.heading_shift` (0 to 5) moves every heading down. It replaces the
  `heading-level-shift` extension, which Carve 0.2 removed; listing that name
  fails the build with a message that names the setting (#53).
- Include warnings name the cause (`include-not-found`, `include-outside-root`,
  ...) instead of one `include-unresolved`, and the 0.1 denial line at
  `--verbose` is gone. Without `carve.includes`, lint reports each directive as
  `include-no-resolver` (#42, #44).

### Changed

- `carve.extensions` enables the 0.2 standard extensions. Each 0.1 name the
  0.2 engine has maps to its `carve.*` counterpart, the navigation extensions
  included, and lint ignores them (#46, #48).
- The `fenced-render-graphviz` and `fenced-render-plantuml` presets claim both
  of their 0.1 fence words (`dot` and `graphviz`, `plantuml` and `puml`)
  (#47).

## [0.1.5] - 2026-11-12

### Changed

- Developed and tested against carve-lang 0.1.14; the gemspec floor stays at
  0.1.11 (#40). Upgrading the engine changes published pages: braced cell
  alignment (`|={>}`) renders header cells with alignment, and an erased `%%`
  line no longer splits its paragraph.
- With carve-lang 0.1.14, `carve.lint` reports a `---` break as
  `thematic-break-spelling` (write `***`) and `|=<` `|=~` `|=>` as
  `deprecated-cell-alignment` (write `|={<}` `|={~}` `|={>}`), so a
  `carve.lint: strict` build can start failing after the upgrade (#40).

## [0.1.4] - 2026-10-23

### Added

- `carve.lint: true` reports Carve lint findings as build warnings with the
  page, line and rule id; `carve.lint: strict` fails the build after every page
  is reported. With `carve.includes` on, included files are linted too.
  markup-carve/jekyll-carve#34

### Changed

- carve-lang 0.1.11 is the minimum engine, because `carve.lint` needs the
  linter it is the first to expose. Two rendering changes come with the newer
  engine: a quote-prefixed `+` needs a space after each `>`, so `>+` renders as
  text, and an include of a file that is not valid UTF-8 is refused with an
  `include-non-text` warning instead of being spliced.
  markup-carve/jekyll-carve#33, markup-carve/jekyll-carve#34

## [0.1.3] - 2026-10-08

### Changed

- The development engine pin moves from carve-rb v0.1.4 to v0.1.7, so a routine
  run here measures the engine a consumer resolves rather than one three
  releases behind it. Four rendering changes come with it, each visible on a
  published page: a cross-reference whose target differs only in case stays
  literal text rather than resolving; a named container whose metadata slot is
  not separated by a space opens the container rather than rendering its opener
  as prose; explicit table body counts are consumed into one `<tbody>` per count
  instead of leaking into the output as a `body-rows` attribute on `<table>`;
  and a fence that is a description body's own block gives an empty payload no
  content. markup-carve/jekyll-carve#28

### Added

- `spec/rendering_rulings_spec.rb` holds the engine to those four rulings by
  direction rather than by a golden, because nothing in the suite could see a
  rendering change before: the pin sat three releases behind with all 64
  examples green. Every example in the new file fails on carve-rb v0.1.4.
  markup-carve/jekyll-carve#28

## [0.1.2] - 2026-09-21

### Added

- Expand `{{ path }}` includes for file-backed pages, contained to a root,
  through new `carve.includes` and `carve.include_root` settings. Off by
  default; a conversion with no page behind it stays literal. Every resolved
  target is registered with Jekyll's regeneration path. Include expansion needs
  carve-lang 0.1.4; on an older engine a page with `carve.includes` on raises an
  ArgumentError naming the installed version instead of a `NoMethodError`.
  markup-carve/jekyll-carve#18, markup-carve/jekyll-carve#22

### Changed

- The development engine pin moves to released carve-rb v0.1.4. The supported
  consumer range stays `>= 0.1.1, < 0.2.0`: everything but the opt-in include
  path works on 0.1.1 through 0.1.3.

## [0.1.1] - 2026-08-27

### Changed

- The development pin moves to released `carve-lang` 0.1.2, so the suite covers
  the current embedded engine and output surface. The supported consumer range
  remains `>= 0.1.1, < 0.2.0`: 0.1.1 still satisfies this converter's API and
  security requirements. On the engine's own 0.x scheme `0.1` is the major and the third digit
  the minor, so the previous open range admitted, by the engine's own rules, a
  release declared breaking
  ([#9](https://github.com/markup-carve/jekyll-carve/issues/9)).

### Added

- `carve.symbols` in `_config.yml` supplies the `:name:` symbol map, as an
  inline mapping, a path to a JSON object, or a list of both merged left to
  right. Without it `:smile:` renders as literal text. The map is substituted
  raw by the engine, so it is read only from the site's own configuration and
  from files at paths named there ([#7](https://github.com/markup-carve/jekyll-carve/issues/7)).

## [0.1.0] - 2026-08-19

### Added

- Jekyll converter for the Carve markup language. `.crv` pages render to HTML
  through the native `carve-lang` gem, with no parser reimplemented here.

### Fixed

- The development engine could be replaced silently. `Gemfile` selected a
  sibling `../carve-rb` checkout whenever that directory merely existed, so
  having one beside this repository swapped the pinned engine for whatever that
  working tree was parked on - with nothing in the diff and nothing in the
  output to say so. Measured: a sibling one day stale left `bundle exec rspec`
  12 of 12 green while the engine under it still emitted
  `srcset="safe.png 1x, javascript:alert(1) 2x"` unsanitized, and bumping the
  `ref:` changed nothing because that branch was never taken. The escape hatch
  is opt-in through `CARVE_RB_PATH` now.
- The pinned carve-rb revision moves 32 commits forward, onto the release
  freeze. The engine it builds no longer carries the list-valued URL defect.

### Security

- The `carve-lang` floor moves to `>= 0.1.1`. At `>= 0.1.0` a consumer could
  resolve carve-lang 0.1.0, which predates the Carve 0.1.3 security release and
  renders a list-valued URL attribute unsanitized - so this plugin's own suite
  could be green while every install of it carried a vulnerable engine. 0.1.1 is
  the rebuild onto carve-rs 0.1.3, and the development pin moves to that tag's
  commit so the engine under `bundle exec rspec` is the one the gemspec now
  requires.
