# frozen_string_literal: true

require "digest/sha2"
require "json"
require "pathname"
require "set"

require "jekyll"
require "carve"

require "jekyll/carve/version"
require "jekyll/carve/regenerator"

module Jekyll
  module Carve
    # Jekyll converter for the Carve markup language.
    #
    # Registers the `.crv` file extension and renders Carve
    # bodies to HTML by delegating to the native `carve-lang` gem
    # (Carve.to_html). No parsing is reimplemented here; this is a thin
    # Jekyll::Converter adapter over the engine.
    class Converter < Jekyll::Converter
      # File extensions this converter handles (lowercased, with and without
      # the leading dot so callers may pass either form).
      EXTENSIONS = %w[.crv].freeze

      safe true
      priority :low

      # Does the given file extension belong to Carve?
      #
      # Accepts both ".crv" and "crv" (Jekyll passes the dotted form).
      #
      # ext - The String extension to check.
      #
      # Returns true if it matches, false otherwise.
      def matches(ext)
        return false if ext.nil?

        normalized = ext.to_s.downcase
        normalized = ".#{normalized}" unless normalized.start_with?(".")
        EXTENSIONS.include?(normalized)
      end

      # The output extension for a converted Carve file.
      #
      # Jekyll appends this string directly to the output path
      # (":basename:output_ext"), so it MUST include the leading dot to
      # produce "index.html" rather than "indexhtml". This matches Jekyll's
      # own Markdown converter, which returns ".html".
      #
      # Returns ".html".
      def output_ext(_ext)
        ".html"
      end

      # Convert a Carve document body to HTML.
      #
      # Jekyll strips the YAML front matter before calling this, so `content`
      # is the Carve body only.
      #
      # content - String body of the source file (front matter removed).
      #
      # Returns the rendered HTML String.
      def convert(content)
        require_carve_02!
        document = Rendering.current
        excerpt = document if document.is_a?(Jekyll::Excerpt)
        document = excerpt.doc if excerpt
        root = include_root
        include_page = !(root.nil? || source_path(document).nil?)
        @logged_includes = Set.new
        note_settings(document, excerpt)
        html = render(content.to_s, document, include_page ? root : nil, excerpt: excerpt)
        # An excerpt lacks the ids below its cut; its whole document is linted instead.
        lint(content.to_s, document, include_page ? root : nil) if lint_mode && !excerpt
        html
      end

      # How `carve.lint` is set: nil (off), :warn or :strict.
      #
      # `true` logs each finding as a build warning; `"strict"` also fails the
      # build once every page has been linted.
      def lint_mode
        case (value = carve_config["lint"])
        when nil, false then nil
        when true then :warn
        when "strict", :strict then :strict
        else
          raise ArgumentError,
                "carve.lint: expected true, false or \"strict\", got #{value.inspect}"
        end
      end

      # The engine's lint `rules` map from `carve.lint_rules`, or nil.
      #
      # A mapping of rule id to on/off, or a list of rule ids to turn on.
      # YAML 1.1 reads a bare `on`/`off` as a boolean, so both spellings work.
      # A probe lint turns an unknown rule id into one clear error up front.
      def lint_rules
        lint_setting("lint_rules") { |value| parse_lint_rules(value) }
      end

      # The platforms named under `carve.lint_platforms`, or nil.
      #
      # The engine's platform rules (`platform-issue-reference`,
      # `platform-mention-token`) check a page only for a named platform.
      def lint_platforms
        lint_setting("lint_platforms") { |value| parse_lint_platforms(value) }
      end

      # Lint findings counted under `carve.lint: strict` since the last reset.
      def lint_findings
        @lint_findings ||= 0
      end

      # Fail the build when strict lint counted a finding.
      #
      # Called from the `:site, :post_render` hook below, so every page is
      # linted and reported before the build stops.
      def check_lint!
        # Validate the settings even when no Carve page was converted.
        if lint_mode
          lint_rules
          lint_platforms
        end
        return unless lint_mode == :strict && lint_findings.positive?

        raise Jekyll::Errors::FatalException,
              "carve.lint: #{lint_findings} lint finding(s) under strict mode; see the warnings above"
      end

      # Drop the strict-mode count, so each build is judged on its own.
      def reset_lint
        @lint_findings = 0
        @lint_settings = nil
        @include_sources = nil
      end

      # The metadata key whose edges are settled before this document renders
      # (see Jekyll::Carve::IncludeEdges), or nil when it is not a Carve page.
      def include_edges_key(document)
        regenerator_key(document) if matches(document.extname)
      end

      include Jekyll::Carve::ConverterReports

      # The effective settings behind every rendered page, for the incremental
      # build to compare, or nil when one is invalid. Symbol files count by
      # content, read apart from `carve_symbols`: a hook may still set the map.
      # Given a table, that one is read in place of the configured one. The
      # versions count too, as another engine may render a page differently.
      def settings_fingerprint(carve = nil)
        return self.class.new(@config.merge("carve" => carve)).settings_fingerprint if carve

        lint = lint_mode
        symbols = symbol_sources.map { |source| source.is_a?(String) ? [source, load_symbol_file(source)] : source }
        settings = [::Carve::VERSION, VERSION, engine_extensions, heading_shift, raw_html?, symbols, include_root,
                    lint, lint && lint_rules&.sort, lint && lint_platforms]
        Digest::SHA256.hexdigest(settings.inspect)
      rescue ArgumentError
        nil
      end

      # The containment root configured under `carve.include_root`, or nil when
      # `carve.includes` is off.
      #
      # A configured value is handed to the engine exactly as written. The
      # engine refuses a relative root, and that refusal is what keeps
      # containment off whatever directory the build ran from; expanding it
      # here would mean it never fires. The default is Jekyll's own source
      # directory, which this package derives rather than reads, so that one is
      # expanded.
      def include_root
        includes = carve_config["includes"]
        unless [nil, true, false].include?(includes)
          raise ArgumentError, "carve.includes: expected true or false, got #{includes.inspect}"
        end
        return nil unless includes

        configured = carve_config["include_root"]
        return File.expand_path(site_source) if configured.nil?
        return configured if configured.is_a?(String) && !configured.empty?

        raise ArgumentError, "carve.include_root: expected an absolute path, got #{configured.inspect}"
      end

      # Carve extensions configured under `carve.extensions` in _config.yml.
      #
      # Returns an Array of extension names (Strings/Symbols passed through to
      # the engine). Empty when nothing is configured.
      def carve_extensions
        Array(carve_config["extensions"])
      end

      # The `:name:` symbol map configured under `carve.symbols` in _config.yml.
      #
      # Carve parses `:name:` in core, but what a name renders as is a render
      # option, so a document reaching the engine without a map renders the
      # shortcode as its own source text.
      #
      # The key accepts three shapes:
      #
      #   carve:
      #     symbols:                    # a mapping, written inline
      #       smile: "😄"
      #
      #   carve:
      #     symbols: _data/symbols.json # a path to a JSON object
      #
      #   carve:
      #     symbols:                    # both, merged left to right
      #       - _data/emoji.json
      #       - { ship: "🚀" }
      #
      # A path is resolved against the site source and clamped inside it, so it
      # names a file in the project and never one outside it.
      #
      # SECURITY: the engine substitutes a symbol value as TRUSTED RAW output -
      # it is NOT escaped, so `{ "l" => "<img src='/l.svg'>" }` emits a real
      # element. carve-rb states the rule this inherits: "NEVER build a symbols
      # map out of untrusted / user-supplied input." That is why the only
      # inputs here are _config.yml and files at paths named in it. Page
      # content and front matter cannot reach this method - `convert` ignores
      # its argument when building the map, and Jekyll hands a converter no
      # front matter at all.
      #
      # Returns a Hash of String name => String value, or nil when nothing is
      # configured (nil, so the engine keeps its own default rather than being
      # told there are no symbols).
      def carve_symbols
        return @symbols if defined?(@symbols)

        @symbols_setting = carve_config["symbols"].dup
        @symbols = build_symbols
      end

      # The `carve` table as a render reads it now: the symbol map stays as the
      # first render of the build resolved it.
      def carve_render_config
        defined?(@symbols) ? carve_config.merge("symbols" => @symbols_setting) : carve_config
      end

      # Drop the cached map, so the next render resolves it again.
      #
      # Called from the `:site, :after_reset` hook at the bottom of this file,
      # which is what makes the map resolve once per BUILD rather than once per
      # process. Jekyll instantiates converters from `Site#initialize` while
      # `Site#process` calls only `reset`, so under `jekyll serve --watch` ONE
      # converter instance serves every rebuild - and a map memoized outright
      # would keep serving a file the author has since edited.
      #
      # Returns nothing.
      def reset_symbols
        remove_instance_variable(:@symbols) if defined?(@symbols)
      end

      # The `carve` table from _config.yml, or an empty Hash.
      def carve_config
        config = @config.is_a?(Hash) ? @config["carve"] : nil
        config.is_a?(Hash) ? config : {}
      end

      # `carve.raw_html: true` emits `=html` blocks and spans verbatim. Carve
      # 0.2 escapes them by default.
      def raw_html?
        carve_config["raw_html"] == true
      end

      # `carve.heading_shift` moves every heading down by 0 to 5 levels.
      def heading_shift
        value = carve_config.fetch("heading_shift", 0)
        return value if value.is_a?(Integer) && value.between?(0, 5)

        raise ArgumentError, "carve.heading_shift: expected a number from 0 to 5, got #{value.inspect}"
      end

      private

      # `carve.lint_rules` read into a Hash of rule id => "on"/"off", or nil.
      def parse_lint_rules(value)
        return nil if value.nil?

        value = value.to_h { |name| [name, "on"] } if value.is_a?(Array) && value.all?(String)
        unless value.is_a?(Hash)
          raise ArgumentError,
                "carve.lint_rules: expected a mapping of rule ids to on or off, or a list of rule ids, " \
                "got #{value.inspect}"
        end
        return nil if value.empty?

        rules = value.to_h { |name, state| lint_rule_entry(name, state) }
        probe_lint("carve.lint_rules", rules: engine_rules(rules))
        rules
      end

      # The entries of `carve.lint_rules` that the engine's `rules` option takes.
      def engine_rules(rules)
        rules.except(*PARSE_CODES)
      end

      # One `carve.lint_rules` entry as [rule id, "on" or "off"].
      def lint_rule_entry(name, state)
        state = state ? "on" : "off" if [true, false].include?(state)
        unless name.is_a?(String) && %w[on off].include?(state)
          raise ArgumentError, "carve.lint_rules: #{name.inspect}: expected on or off, got #{state.inspect}"
        end

        [name, state]
      end

      # `carve.lint_platforms` checked against the engine, or nil.
      def parse_lint_platforms(value)
        return nil if value.nil? || value == []
        unless value.is_a?(Array) && value.all?(String)
          raise ArgumentError, "carve.lint_platforms: expected a list of platform names, got #{value.inspect}"
        end

        probe_lint("carve.lint_platforms", platforms: value)
        value
      end

      # A parsed `carve.<key>` lint setting, parsed and probed once per value.
      # The cache keeps a copy, so a setting changed in place is read again.
      def lint_setting(key)
        @lint_settings ||= {}
        value = carve_config[key]
        cached = @lint_settings[key]
        return cached[1] if cached && cached[0] == value

        parsed = yield value
        @lint_settings[key] = [Marshal.load(Marshal.dump(value)), parsed]
        parsed
      end

      # Whether `carve.lint_rules` turns this rule id off.
      def lint_rule_off?(code)
        lint_rules&.fetch(code.to_s, nil) == "off"
      end

      # Ask the engine about a lint option, so a typo fails with the setting's name.
      def probe_lint(setting, **options)
        ::Carve.lint("", **options)
      rescue ::Carve::EngineError => e
        # carve-lang 0.2.4 says "invalid" where 0.2.3 said "unknown".
        reason = e.message.sub(/\Aoption \w+: /, "").sub(/\Ainvalid (?=rule |platform )/, "unknown ")
        raise ArgumentError, "#{setting}: #{reason}"
      end

      # carve-lang's default cap on include warnings per page.
      INCLUDE_WARNING_LIMIT = 100

      # Include notices on an expanded file, which the engine does not cap.
      UNCAPPED_INCLUDE_NOTICES = %w[
        include-attributes-unused include-expanded-roundtrip include-footnote-rename
        include-heading-clamp include-id-rename include-lines-table-rows-hint
      ].freeze

      # Codes the parser reports. Lint shows them too, but they are no lint rules:
      # carve-lang 0.2.4 and later refuses them in `rules`, so this plugin drops
      # them itself when `carve.lint_rules` turns one off.
      PARSE_CODES = %w[
        delimited-table-malformed duplicate-abbreviation-definition duplicate-footnote-definition
        duplicate-id duplicate-link-reference-definition duplicate-snippet fence-opener-fallback
        fence-title-syntax include-budget include-cols-duplicate include-cols-invalid
        include-cycle include-depth include-heading-clamp include-lines-out-of-range
        include-no-resolver include-non-text include-not-found include-option-invalid
        include-outside-root include-region-invalid include-rows-out-of-range include-section
        include-selection-conflict include-unreadable unclosed-code-fence unclosed-comment-fence
        unclosed-container-fence unclosed-frontmatter
      ].freeze

      # Check the 0.2 API as well as the declared dependency range.
      def require_carve_02!
        return if ::Carve.respond_to?(:call)

        raise ArgumentError,
              "jekyll-carve needs the Carve 0.2 carve-lang; " \
              "the installed carve-lang #{::Carve::VERSION} is a 0.1 engine"
      end

      # The Carve 0.2 standard extensions each 0.1 extension name stands for. A
      # name missing here and not starting with `carve.` reaches the engine as
      # written.
      LEGACY_EXTENSIONS = {
        "autolink" => ["carve.autolink"],
        "citations" => ["carve.references"],
        "code-callouts" => ["carve.codeCallouts"],
        "code-group" => ["carve.codeGroup"],
        "color-swatch" => ["carve.colorSwatch"],
        "details" => ["carve.details"],
        "external-links" => ["carve.externalLinks"],
        "fenced-render" => ["carve.fencedRender.mermaid"],
        "fenced-render-abc" => ["carve.fencedRender.abc"],
        "fenced-render-chart" => ["carve.fencedRender.chart"],
        "fenced-render-d2" => ["carve.fencedRender.d2"],
        "fenced-render-graphviz" => ["carve.fencedRender.graphviz", "carve.fencedRender.dot"],
        "fenced-render-plantuml" => ["carve.fencedRender.plantuml", "carve.fencedRender.puml"],
        "fenced-render-vega-lite" => ["carve.fencedRender.vega-lite"],
        "fenced-render-wavedrom" => ["carve.fencedRender.wavedrom"],
        "glossary" => ["carve.glossary"],
        "heading-numbers" => ["carve.headingNumbers"],
        "heading-permalinks" => ["carve.headingPermalinks"],
        "heading-reference" => ["carve.headingReference"],
        "img-fence" => ["carve.imgFence.img", "carve.imgFence.image"],
        "index" => ["carve.index"],
        "link-policy" => ["carve.linkPolicy"],
        "list-table" => ["carve.listTable"],
        "math-block" => ["carve.mathBlock"],
        "semantic-span" => ["carve.semanticSpan"],
        "smart-quotes" => ["carve.smartQuotes"],
        "spoiler" => ["carve.spoiler", "carve.spoilerBlock"],
        "tab-normalize" => ["carve.tabNormalize"],
        "table-of-contents" => ["carve.toc"],
        "tabs" => ["carve.tabs"],
        "toc" => ["carve.tocPlacement"],
        "wikilinks" => ["carve.wiki"],
      }.freeze

      # Carve 0.2 replaced this extension with the render option `headingShift`.
      REMOVED_HEADING_SHIFT = %w[heading-level-shift carve.headingLevelShift].freeze

      # The 0.2 standard extension names for `carve.extensions`, or nil when the
      # site configured none. 0.1 names are accepted in either spelling.
      def engine_extensions
        names = carve_extensions.flat_map do |entry|
          name = entry.to_s
          if REMOVED_HEADING_SHIFT.include?(name.tr("_", "-"))
            raise ArgumentError,
                  "carve.extensions: #{name} is no extension in Carve 0.2; set carve.heading_shift: 1 instead"
          end
          next [name] if name.start_with?("carve.")
          LEGACY_EXTENSIONS.fetch(name.tr("_", "-"), [name])
        end.uniq
        names.empty? ? nil : names
      end

      # The standard renderer for each enabled extension. The one of
      # `carve.references` claims `:cite` too, and the engine refuses two claims.
      def engine_renderers(names)
        return nil if names.nil?

        names -= ["carve.cite"] if names.include?("carve.references")
        names.to_h { |name| [name, "standard"] }
      end

      def shift_option
        shift = heading_shift
        shift.zero? ? {} : { heading_shift: shift }
      end

      def render(content, document, root, excerpt: nil)
        extensions = engine_extensions
        shift = shift_option
        symbols = carve_symbols
        if root.nil?
          return ::Carve.to_html(content,
                                 extensions: extensions,
                                 renderers: engine_renderers(extensions),
                                 symbols: symbols,
                                 raw_html: raw_html?,
                                 **shift)
        end

        unless ::Carve.respond_to?(:to_html_with_includes)
          raise ArgumentError, "carve.includes: the installed carve-lang is too old; upgrade it to 0.1.4 or later"
        end

        begin
          result = ::Carve.to_html_with_includes(content,
                                                 root: root,
                                                 source_path: source_path(document),
                                                 extensions: extensions,
                                                 renderers: engine_renderers(extensions),
                                                 symbols: symbols,
                                                 raw_html: raw_html?,
                                                 **shift)
        rescue ArgumentError => e
          # An error naming another option is not about the root.
          raise if e.message.match?(/\Aoption (?!includes:)/)

          # A relative root, or a page outside it. Both are decided by the
          # engine; what this adds is the key and the page to look at.
          raise ArgumentError,
                "carve.include_root: #{document.relative_path || document.path}: #{e.message}"
        end
        log_includes(result, document, excerpt)
        if excerpt
          read = result.slice(:dependencies)
          Array(read[:dependencies]).each do |dependency|
            next unless dependency[:read] && dependency[:file]

            excerpt.site.regenerator.carve_read(File.join(root, dependency[:file].to_s))
          end
          excerpt.carve_inputs << ->(reader) { register_includes(read, reader, root) }
        else
          register_includes(result, document, root)
        end
        result[:value]
      end

      # Tell the incremental build which settings this render gets.
      def note_settings(document, excerpt)
        site = document.site if document.respond_to?(:site)
        return unless site.respond_to?(:carve_live_settings) && site.incremental?

        settings = site.carve_live_settings
        return site.carve_rendered_with(document, settings) unless excerpt

        excerpt.carve_inputs << ->(reader) { reader.site.carve_rendered_with(reader, settings) }
      end

      # Log each lint finding as a build warning, located in the source file.
      #
      # Runs after rendering, so a bad include root is reported by the render
      # path with its own message. With includes on, the include-* findings
      # repeat the include warnings `log_includes` already logged, so they
      # are counted but not logged twice.
      def lint(content, document, root)
        page = document && (document.relative_path || document.path).to_s
        page = "(no page)" if page.nil? || page.empty?
        # 0.2 lint reads no extensions (C2-W-109).
        options = {}
        options[:rules] = engine_rules(lint_rules) if lint_rules
        options[:platforms] = lint_platforms if lint_platforms
        options.update(root: root, source_path: source_path(document)) if root
        # `rules` does not reach the parse codes, so one turned off is dropped here.
        reported = ::Carve.lint(content, **options)
        findings = reported.reject { |finding| lint_rule_off?(finding[:code]) }
        offset = front_matter_lines(document)
        own = root && Pathname.new(source_path(document)).relative_path_from(Pathname.new(root)).to_s
        lines = Hash.new do |cache, origin|
          cache[origin] = LineIndex.new(origin ? File.read(File.join(root, origin), encoding: "utf-8") : content)
        end
        findings.each do |finding|
          next if root && @logged_includes.include?(include_key(finding))

          origin = finding[:file]
          origin = nil if origin == own
          line, column = lines[origin].position(finding.dig(:range, :startOffset).to_i)
          where = if origin
                    "#{page} (#{origin}:#{line}:#{column})"
                  else
                    "#{page}:#{line + offset}:#{column}"
                  end
          Jekyll.logger.warn "Carve lint:", "#{where}: #{finding[:code]}: #{finding[:message]}"
        end
        return unless lint_mode == :strict

        @lint_findings = lint_findings + findings.size
        @lint_findings += hidden_by_limit(page, reported, findings) if root
      end

      # 1 when rules turned off dropped findings and the lint pass reached the
      # engine's include warning cap: a finding past the cap may be hidden, and
      # carve-lang 0.2.3 lint reports no suppressed count, so strict fails closed.
      def hidden_by_limit(page, reported, findings)
        return 0 if findings.size == reported.size
        return 0 if reported.count { |finding| capped_include?(finding[:code].to_s) } < INCLUDE_WARNING_LIMIT

        Jekyll.logger.warn "Carve lint:",
                           "#{page}: include warnings past the engine limit may hide findings; strict counts them"
        1
      end

      # What identifies one include warning across the render and lint passes.
      def include_key(warning)
        [warning[:code].to_s, warning[:file], warning.dig(:range, :startOffset)]
      end

      # Whether the engine's include warning cap covers this code: include
      # failures do, the notices about an included file that did expand do not.
      def capped_include?(code)
        code.start_with?("include-") && !UNCAPPED_INCLUDE_NOTICES.include?(code)
      end

      # Lines of YAML front matter above the body, so a finding names the line
      # in the file. Jekyll strips the front matter before `convert` sees it.
      def front_matter_lines(document)
        path = source_path(document)
        return 0 if path.nil? || !File.file?(path)

        match = Jekyll::Document::YAML_FRONT_MATTER_REGEXP.match(File.read(path, encoding: "bom|utf-8"))
        match ? match[0].count("\n") : 0
      end

      # Surface what expansion degraded.
      #
      # Carve 0.2 names the cause in the code (C2-N-061), so a missing file
      # and a containment refusal are told apart by the warning itself. A warning
      # an excerpt shares with its document is logged for the first of the two.
      def log_includes(result, document, excerpt)
        page = document.relative_path || document.path
        sources = @include_sources ||= {}
        Array(result[:warnings]).each do |warning|
          next unless warning[:code].to_s.start_with?("include-") && warning[:channel] == "parse"
          next if lint_mode && lint_rule_off?(warning[:code])

          @logged_includes << include_key(warning)
          source = excerpt ? :excerpt : :document
          first = sources[[page, *include_key(warning), warning[:message]]] ||= source
          next unless first == source

          origin = warning[:file]
          where = origin && origin != page ? "#{page} (#{origin})" : page
          Jekyll.logger.warn "Carve:", "#{where}: #{warning[:code]}: #{warning[:message]}"
        end
        suppressed = result[:suppressedWarnings].to_i
        if suppressed.positive? && !excerpt
          Jekyll.logger.warn "Carve:",
                             "#{page}: #{suppressed} further include warnings suppressed"
        end
      end

      # Record what expansion read, so a change to it rebuilds the page.
      def register_includes(result, document, root)
        Array(result[:dependencies]).each do |dependency|
          if dependency[:read] && dependency[:file]
            resolved = File.join(root, dependency[:file].to_s)
            register_dependency(document, resolved)
            # A symlink resolves elsewhere; its own path is watched and reported.
            report_include(document, lexical_target(root, dependency), Pathname.new(resolved).cleanpath.to_s)
          else
            watch_unresolved_include(document, root, dependency)
          end
        end
      end

      # Rebuild the page once an include that did not resolve is created or
      # changed (a directory, unreadable or non-text target is watched too).
      #
      # The engine reports the directive as written, relative to the file that
      # holds it. A path outside the root is not watched: containment would
      # refuse it anyway. One inside it is watched even when a symlink leads
      # out, so repairing the link rebuilds the page; a change out there costs
      # one rebuild at most. Pathname, not File.expand_path, so a leading `~`
      # stays part of the path as it is for the engine.
      def watch_unresolved_include(document, root, dependency)
        regenerator = document.site&.regenerator
        target = lexical_target(root, dependency)
        return unless regenerator.respond_to?(:metadata) && target

        Jekyll::Carve::IncludeEdges.watch(regenerator, regenerator_key(document), target, document)
      end

      # The directive's path inside the root, symlinks not followed, or nil.
      def lexical_target(root, dependency)
        return nil unless dependency[:path] && dependency[:from]

        base = Pathname.new(root.to_s).cleanpath
        target = base.join(dependency[:from].to_s).dirname.join(dependency[:path].to_s).cleanpath.to_s
        target if target.start_with?(File.join(base.to_s, ""))
      end

      def report_include(document, target, resolved)
        regenerator = document.site&.regenerator
        return unless target && regenerator.respond_to?(:carve_reports)

        key = regenerator_key(document)
        Jekyll::Carve::IncludeEdges.watch_alias(regenerator, key, target, resolved)
        Jekyll::Carve::IncludeEdges.report(regenerator, key, document, target)
      end

      # Tell Jekyll the page has to be rebuilt when this target changes.
      #
      # Only a RESOLVED target is registered. An unresolved dependency reports
      # the directive as written rather than a path relative to the root, so
      # joining it onto the root names the wrong file: a nested `missing.crv`
      # would be recorded against the root rather than against the directory
      # its parent sits in. A fragment appearing later is covered by Jekyll's
      # own watch over the source directory.
      def register_dependency(document, target)
        regenerator = document.site&.regenerator
        return unless regenerator.respond_to?(:add_dependency)

        key = regenerator_key(document)
        # A self-edge adds nothing: Jekyll checks the page's own mtime anyway.
        Jekyll::Carve::IncludeEdges.record(regenerator, key, target, document) unless key == target
      end

      # The path Jekyll's regenerator files this page under. For a page that is
      # the site-source path even when a theme supplied the file.
      def regenerator_key(document)
        return source_path(document) unless document.is_a?(Jekyll::Page) && document.site

        document.site.in_source_dir(document.relative_path)
      end

      # The page's source file as an absolute path, or nil when there is none.
      #
      # `Jekyll::Page#path` is relative, or the front matter `path` value. The
      # file a page was read from, in the site or in a theme, is kept only in
      # `@path`. `Jekyll::Document#path` is already absolute.
      def source_path(document)
        path = document.instance_variable_get(:@path).to_s if document.is_a?(Jekyll::Page)
        path = (document.is_a?(Jekyll::Page) ? document.relative_path : document&.path).to_s if path.to_s.empty?
        return nil if path.empty?
        return path if Pathname.new(path).absolute?

        site = document.respond_to?(:site) ? document.site : nil
        site.respond_to?(:in_source_dir) ? site.in_source_dir(path) : File.expand_path(path, site_source)
      end

      # The configured symbol sources, always as an Array.
      #
      # NOT `Array(value)`: a Hash passed to Kernel#Array comes back as an
      # array of PAIRS ({"a" => "b"} becomes [["a", "b"]]), which would silently
      # shred an inline mapping into something that is no longer a map.
      def symbol_sources
        value = carve_config["symbols"]
        case value
        when nil   then []
        when Array then value
        else            [value]
        end
      end

      # The site source directory a symbol path is resolved against.
      def site_source
        source = @config.is_a?(Hash) ? @config["source"].to_s : ""
        source.empty? ? Dir.pwd : source
      end

      # One configured path, resolved and confined to the site source.
      #
      # Two layers, because they stop different things.
      #
      # `Jekyll.sanitized_path` clamps the LEXICAL path: "../../etc/passwd"
      # comes back as "<source>/etc/passwd", so a written path cannot name a
      # file outside the project.
      #
      # A symlink is not lexical. A link INSIDE the source pointing at a file
      # outside it survives that clamp, and `File.read` follows it - which on a
      # host building a site it did not write would read and potentially
      # publish that file, through a converter that declares `safe true`. So
      # the resolved path is compared against the site source with both sides
      # fully resolved. Jekyll takes the same posture in safe mode: its reader
      # excludes symlinked entries outright.
      def symbol_path(relative_path)
        path = Jekyll.sanitized_path(site_source, relative_path)
        real, root = begin
          [File.realpath(path), File.realpath(site_source)]
        rescue SystemCallError
          # Nothing there to resolve. load_symbol_file raises naming the path.
          return path
        end
        return real if real == root || real.start_with?(root + File::SEPARATOR)

        raise ArgumentError,
              "carve.symbols: #{relative_path} resolves to #{real}, which is " \
              "outside the site source #{root}"
      end

      # Merge every configured source, left to right, into one map.
      def build_symbols
        merged = symbol_sources.each_with_object({}) do |source, out|
          case source
          when Hash   then out.merge!(normalize_symbols(source, "carve.symbols"))
          when String then out.merge!(load_symbol_file(source))
          else
            raise ArgumentError,
                  "carve.symbols: expected a mapping or a path to a JSON file, " \
                  "got #{source.class}"
          end
        end
        merged.empty? ? nil : merged
      end

      # Read one JSON file named by carve.symbols.
      #
      # A misconfigured map is raised rather than warned past: every page loses
      # every symbol, and a build that renders `:smile:` as text with a line in
      # the log is the version of this that costs an afternoon.
      def load_symbol_file(relative_path)
        path = symbol_path(relative_path)
        raise ArgumentError, "carve.symbols: no such file: #{path}" unless File.file?(path)

        begin
          parsed = JSON.parse(File.read(path))
        rescue JSON::ParserError => e
          raise ArgumentError, "carve.symbols: #{path} is not valid JSON: #{e.message}"
        end
        unless parsed.is_a?(Hash)
          raise ArgumentError,
                "carve.symbols: #{path} must hold a JSON object mapping a name " \
                "to its value, got #{parsed.class}"
        end

        normalize_symbols(parsed, path)
      end

      # Check one source and key it by String name.
      #
      # These are Hash keys of a shortcode map, NOT Ruby Symbols - `carve.symbols`
      # and the `Strings/Symbols passed through` of `carve_extensions` are
      # different things that share a word. A name IS coerced, because YAML
      # hands back a Symbol or a boolean for some unquoted keys (`:on:` is a
      # perfectly ordinary shortcode to want) and a name never reaches output.
      #
      # A VALUE is not coerced. It goes into the page RAW, so `count: 1` or a
      # nested mapping is a mistake worth stopping the build for rather than
      # something to stringify and emit. The engine draws the same line: it
      # raises TypeError on a non-String value.
      def normalize_symbols(map, origin)
        map.each_with_object({}) do |(name, value), out|
          unless value.is_a?(String)
            raise ArgumentError,
                  "#{origin}: the value for #{name.to_s.inspect} must be a string, " \
                  "got #{value.class}"
          end

          out[name.to_s] = value
        end
      end
    end

    # Where each line of a text starts, so that locating a finding reads one
    # line and not everything above it.
    class LineIndex
      def initialize(text)
        @bytes = text.b
        @starts = [0]
        while (newline = @bytes.index("\n", @starts.last))
          @starts << (newline + 1)
        end
      end

      # A 1-based line and character column for a UTF-8 byte offset.
      def position(offset)
        offset = offset.clamp(0, @bytes.bytesize)
        line = @starts.bsearch_index { |start| start > offset } || @starts.size
        start = @starts[line - 1]
        [line, @bytes[start...offset].force_encoding("utf-8").scrub("").length + 1]
      end
    end

    # Which document Jekyll is rendering right now.
    #
    # `Jekyll::Converter#convert` is handed a String and nothing else, so a
    # converter cannot see the file the body came from - and an include has to
    # resolve against that file. The `:pre_render` hook carries it, and Jekyll
    # renders documents one at a time, so the current one is a thread-local
    # rather than a queue. An excerpt runs no hooks and renders in the middle of
    # the page that shows it, so `scoped` sets it and restores that page.
    module Rendering
      KEY = :jekyll_carve_document

      module_function

      def current
        Thread.current[KEY]
      end

      def with(document)
        Thread.current[KEY] = document
      end

      def clear
        Thread.current[KEY] = nil
      end

      # Run one render, then restore the previous document even on an error.
      def scoped(document)
        previous = current
        with(document) if document.is_a?(Jekyll::Excerpt)
        yield
      ensure
        Thread.current[KEY] = previous
      end
    end

    # Jekyll renders an excerpt once and hands the result to every page showing
    # it, so what it read is registered with each of those pages here.
    module ExcerptInputs
      def output
        html = super
        case (reader = Rendering.current)
        when nil, self then nil
        when Jekyll::Excerpt then reader.carve_inputs.concat(carve_inputs - reader.carve_inputs)
        else
          carve_inputs.each { |register| register.call(reader) }
        end
        html
      end

      def carve_inputs
        @carve_inputs ||= []
      end
    end

    module RenderScope
      def run
        Rendering.scoped(document) { super }
      end
    end
  end
end

Jekyll::Renderer.prepend(Jekyll::Carve::RenderScope)
Jekyll::Excerpt.prepend(Jekyll::Carve::ExcerptInputs)

Jekyll::Hooks.register %i[pages documents], :pre_render do |document|
  Jekyll::Carve::Rendering.with(document)
  Array(document.site&.converters).each do |converter|
    converter.open_include_report(document) if converter.is_a?(Jekyll::Carve::Converter)
  end
end

Jekyll::Hooks.register %i[pages documents], :post_render do |document|
  Jekyll::Carve::Rendering.clear if Jekyll::Carve::Rendering.current.equal?(document)
end

# Resolve the symbol map once per build rather than once per process.
#
# `Site#reset` runs at the top of every `Site#process`, including every rebuild
# under `jekyll serve --watch`, and it is the only site event that fires on a
# rebuild without also re-instantiating the converters. See
# Jekyll::Carve::Converter#reset_symbols.
#
# `converters` is nil the first time this fires: `Site#initialize` calls `reset`
# BEFORE `setup`, and `setup` is what builds the converter list.
Jekyll::Hooks.register :site, :after_reset do |site|
  Array(site.converters).each do |converter|
    next unless converter.is_a?(Jekyll::Carve::Converter)

    converter.reset_symbols
    converter.reset_lint
  end
end

# `carve.lint: strict` fails here, after every page was linted and before any
# output is written.
Jekyll::Hooks.register :site, :post_render do |site|
  Array(site.converters).each do |converter|
    next unless converter.is_a?(Jekyll::Carve::Converter)

    converter.reconcile_include_edges(site)
    converter.check_lint!
  end
end
