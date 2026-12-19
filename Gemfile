# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# The engine is the RELEASED carve-lang gem, pinned to an exact version, so a
# development run measures a version a consumer can install. It used to be a
# carve-rb git revision; released versions replaced that once carve-rb shipped
# precompiled gems on every platform CI runs.
#
# The exact version and the gemspec floor are different claims. The floor is
# the oldest engine this plugin works with; this pin is the engine the suite
# measures, moved forward as carve-lang releases. `script/verify_engine_pin.rb`
# reads it back in CI: the Gemfile, the resolved bundle and the loaded library
# must name the same version, from RubyGems.
#
# There is no committed Gemfile.lock: CI resolves dependencies on each supported
# Ruby version, so the suite also catches changes in transitive dependencies.
raise "CARVE_RB_PATH is unsupported by this published-engine bundle" if ENV["CARVE_RB_PATH"]

gem "carve-lang", "= 0.2.3"
