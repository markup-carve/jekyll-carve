# jekyll-carve

[![CI](https://img.shields.io/github/actions/workflow/status/markup-carve/jekyll-carve/ci.yml?branch=main&label=CI)](https://github.com/markup-carve/jekyll-carve/actions/workflows/ci.yml)
[![Gem](https://img.shields.io/gem/v/jekyll-carve)](https://rubygems.org/gems/jekyll-carve)
[![License](https://img.shields.io/github/license/markup-carve/jekyll-carve)](LICENSE)

Jekyll converter for `.crv` pages, using the Carve 0.2 engine. It renders Carve pages through the native engine. Read the [Carve documentation](https://markup-carve.github.io/carve/) for the language syntax.

## Install

```sh
bundle add jekyll-carve
```

## Usage

```yaml
plugins: [jekyll-carve]
```

Report lint findings as build warnings, with single rules turned on or off:

```yaml
carve:
  lint: true
  lint_rules:
    heading-marker-mixed: on
```

Every setting is described in the [guide](docs/guide.md#configuration).

## Documentation

- [Carve documentation](https://markup-carve.github.io/carve/)
- [Documentation index](docs/README.md)
- [Development](docs/development.md)
