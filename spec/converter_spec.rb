# frozen_string_literal: true

require "json"
require "tmpdir"

require "jekyll-carve"

RSpec.describe Jekyll::Carve::Converter do
  subject(:converter) { described_class.new(config) }

  let(:config) { {} }

  describe "#matches" do
    it "matches the dotted .crv extension" do
      expect(converter.matches(".crv")).to be(true)
    end

    it "matches the bare crv extension" do
      expect(converter.matches("crv")).to be(true)
    end

    it "does not match the .carve extension" do
      expect(converter.matches(".carve")).to be(false)
    end

    it "is case-insensitive" do
      expect(converter.matches(".CRV")).to be(true)
    end

    it "does not match markdown" do
      expect(converter.matches("md")).to be(false)
      expect(converter.matches(".markdown")).to be(false)
    end

    it "does not blow up on nil" do
      expect(converter.matches(nil)).to be(false)
    end
  end

  describe "#output_ext" do
    it "produces an html extension" do
      # Jekyll concatenates this onto the basename, so it includes the dot
      # (".html") to yield index.html. The semantic extension is "html".
      expect(converter.output_ext(".crv")).to eq(".html")
      expect(converter.output_ext(".crv").delete_prefix(".")).to eq("html")
    end
  end

  describe "#convert" do
    it "renders a heading and strong text" do
      html = converter.convert("# Hi *x*")
      expect(html).to include("<h1")
      expect(html).to include("<strong>")
      expect(html).to include("x")
    end

    it "renders a list" do
      html = converter.convert("- one\n- two\n")
      expect(html).to include("<ul>")
      expect(html).to include("<li>")
    end

    context "with configured extensions" do
      let(:config) { { "carve" => { "extensions" => ["math_block"] } } }

      it "reads extensions from Jekyll config" do
        expect(converter.carve_extensions).to eq(["math_block"])
      end

      it "still renders ordinary content" do
        expect(converter.convert("= Title")).to include("<h1")
      end

      it "renders the 0.1 name as its 0.2 standard extension" do
        expect(converter.convert("``` math\nx^2\n```\n")).to include('class="math display"')
      end
    end

    context "with a 0.2 standard extension name" do
      let(:config) { { "carve" => { "extensions" => ["carve.details"] } } }

      it "renders it with its standard renderer" do
        expect(converter.convert("::: details\nBody\n:::\n")).to include("<details>")
      end
    end

    context "with the 0.1 graphviz preset name" do
      let(:config) { { "carve" => { "extensions" => ["fenced-render-graphviz"] } } }

      it "claims the dot fence as 0.1 did" do
        expect(converter.convert("``` dot\ndigraph{a->b}\n```\n")).to include('<pre class="graphviz"')
      end
    end

    {
      "heading_permalinks" => ["# Hi\n", 'class="permalink"'],
      "heading-numbers" => ["# Hi\n", '<span class="section-number">1</span>'],
      "table-of-contents" => ["# Hi\n", '<nav class="toc"'],
      "external_links" => ["[x](https://example.org)\n", 'target="_blank"'],
      "autolink" => ["See https://example.org\n", '<a href="https://example.org">'],
      "heading-reference" => ["# Hi\n", "<h1>Hi</h1>"],
      "link-policy" => ["[x](https://example.org)\n", '<a href="https://example.org">'],
    }.each do |name, (source, visible)|
      context "with the navigation extension #{name}" do
        let(:config) { { "carve" => { "extensions" => [name] } } }

        it "renders it through the engine" do
          expect(converter.convert(source)).to include(visible)
        end
      end
    end

    context "with the 0.1 toc extension" do
      let(:config) { { "carve" => { "extensions" => ["toc"] } } }

      it "places the table where the toc block stands, as 0.1 did" do
        html = converter.convert("# A\n\n::: toc\n:::\n\n## B\n")
        expect(html).to match(%r{<h1>A</h1>\s*<nav class="toc"})
        expect(html).not_to start_with("<nav")
      end
    end

    context "with no carve config" do
      it "defaults to an empty extension list" do
        expect(converter.carve_extensions).to eq([])
      end
    end
  end

  # `:name:` is core Carve syntax, but what a name renders AS is a render
  # option. Without a map the engine renders the shortcode as its own source
  # text, which is correct and is also what a site configuring one does not
  # want. See jekyll-carve#7.
  describe "carve.cite" do
    let(:source) { "See :cite[doe].\n\n::: references\n:: doe\n: A Book\n:::\n" }

    [["carve.cite"], ["citations"], ["carve.cite", "citations"]].each do |names|
      it "links and numbers a citation with #{names.join(" and ")}" do
        html = described_class.new("carve" => { "extensions" => names }).convert(source)
        expect(html).to include('<a href="#ref-doe" data-cite-key="doe">1</a>')
        expect(html).to include('<li id="ref-doe">A Book</li>')
      end
    end
  end

  describe "#carve_symbols" do
    let(:fixtures) { File.expand_path("fixtures", __dir__) }

    context "with no carve.symbols key" do
      it "passes no map, so the engine keeps its own default" do
        expect(converter.carve_symbols).to be_nil
      end

      it "leaves a shortcode as literal text" do
        expect(converter.convert("Ship it :smile:")).to include(":smile:")
      end
    end

    context "with an inline mapping" do
      let(:config) { { "carve" => { "symbols" => { "smile" => "\u{1F604}" } } } }

      it "reads the map from Jekyll config" do
        expect(converter.carve_symbols).to eq({ "smile" => "\u{1F604}" })
      end

      it "renders the mapped name" do
        expect(converter.convert("Ship it :smile:")).to include("\u{1F604}")
      end

      it "leaves an unmapped name literal beside a mapped one" do
        html = converter.convert("Ship it :smile: :shrug:")
        expect(html).to include("\u{1F604}")
        expect(html).to include(":shrug:")
      end

      # A configured map must not loosen the engine's word-boundary guard: a
      # shortcode needs a boundary before its opening colon, so a time, a
      # ratio and a code span are not shortcodes even when the name is mapped.
      it "still requires a word boundary before the opening colon" do
        expect(converter.convert("a:smile:b")).to include("a:smile:b")
        expect(converter.convert("3:smile:4")).to include("3:smile:4")
        expect(converter.convert("`:smile:`")).to include(":smile:")
        expect(converter.convert("`:smile:`")).not_to include("\u{1F604}")
      end

      it "does substitute where the boundary is there" do
        expect(converter.convert("A :smile: here")).to include("\u{1F604}")
      end

      # Kernel#Array turns a Hash into an array of pairs, which would shred an
      # inline mapping into something that is no longer a map.
      it "does not flatten the mapping into pairs" do
        expect(converter.carve_symbols).to be_a(Hash)
      end
    end

    # A NAME is coerced where a value is not: YAML hands back a Symbol or a
    # boolean for some unquoted keys, and a name never reaches the output.
    context "with a name YAML did not hand back as a String" do
      let(:config) { { "carve" => { "symbols" => { :smile => "Y", true => "N" } } } }

      it "keys the map by the String name" do
        expect(converter.carve_symbols).to eq({ "smile" => "Y", "true" => "N" })
      end
    end

    context "with a path to a JSON file" do
      let(:config) { { "source" => fixtures, "carve" => { "symbols" => "symbols.json" } } }

      it "resolves the file relative to the site source" do
        expect(converter.carve_symbols).to eq({ "smile" => "\u{1F604}", "ship" => "\u{1F680}" })
      end

      it "renders a name from the file" do
        expect(converter.convert("Ship it :ship:")).to include("\u{1F680}")
      end

      it "parses the file once and reuses the map" do
        expect(File).to receive(:read).once.and_call_original
        3.times { converter.carve_symbols }
      end
    end

    # Jekyll instantiates converters from Site#initialize while Site#process
    # calls only reset, so ONE converter instance serves every rebuild under
    # `jekyll serve --watch`. A map memoized outright would keep serving a file
    # the author has since edited; the `:site, :after_reset` hook is what scopes
    # the memo to a build.
    context "when a source file changes between builds" do
      around do |example|
        Dir.mktmpdir { |dir| @source = dir and example.run }
      end

      let(:config) { { "source" => @source, "carve" => { "symbols" => "symbols.json" } } }

      def write_map(value)
        File.write(File.join(@source, "symbols.json"), JSON.generate({ "smile" => value }))
      end

      it "picks the edit up on the build after a reset" do
        write_map("FIRST")
        expect(converter.convert("A :smile: here")).to include("FIRST")

        write_map("SECOND")
        converter.reset_symbols
        expect(converter.convert("A :smile: here")).to include("SECOND")
      end

      # The hook is what calls reset_symbols in a real build, so it is pinned
      # here rather than left to be true by inspection.
      it "is reset by the site after_reset hook" do
        write_map("FIRST")
        expect(converter.convert("A :smile: here")).to include("FIRST")

        write_map("SECOND")
        Jekyll::Hooks.trigger(:site, :after_reset, double(converters: [converter]))
        expect(converter.convert("A :smile: here")).to include("SECOND")
      end

      # Site#initialize calls reset BEFORE setup, so the first time this hook
      # fires there is no converter list yet.
      it "survives the hook firing before converters exist" do
        expect { Jekyll::Hooks.trigger(:site, :after_reset, double(converters: nil)) }
          .not_to raise_error
      end
    end

    context "with a list of sources" do
      let(:config) do
        {
          "source" => fixtures,
          "carve"  => { "symbols" => ["symbols.json", { "ship" => "SHIP" }] },
        }
      end

      it "merges left to right, so a later source overrides an earlier one" do
        expect(converter.carve_symbols).to eq({ "smile" => "\u{1F604}", "ship" => "SHIP" })
      end
    end

    # The map is substituted RAW by the engine, so where it may come from is
    # the whole of the security story: _config.yml, and files at paths named
    # in it, clamped inside the site source.
    context "with a path that tries to leave the site source" do
      let(:config) do
        { "source" => fixtures, "carve" => { "symbols" => "../../../../etc/passwd" } }
      end

      it "clamps the path inside the source instead of following it" do
        expect { converter.carve_symbols }
          .to raise_error(ArgumentError, %r{#{Regexp.escape(fixtures)}/etc/passwd})
      end
    end

    # Clamping the written path is only half of it: a symlink inside the source
    # is not lexical, and File.read follows it. This converter declares
    # `safe true`, so a host building a site it did not write must not be able
    # to have a file outside the source read through it.
    context "with a symlink inside the source pointing outside it" do
      around do |example|
        Dir.mktmpdir do |outside|
          Dir.mktmpdir do |source|
            @outside = File.join(outside, "secret.json")
            File.write(@outside, JSON.generate({ "smile" => "LEAKED" }))
            File.symlink(@outside, File.join(source, "symbols.json"))
            @source = source
            example.run
          end
        end
      end

      let(:config) { { "source" => @source, "carve" => { "symbols" => "symbols.json" } } }

      it "refuses to read through it" do
        expect { converter.carve_symbols }
          .to raise_error(ArgumentError, /outside the site source/)
      end
    end

    # The confinement is on where the file RESOLVES, not on symlinks as such:
    # a link that stays inside the source is an ordinary way to organize a site.
    context "with a symlink that stays inside the source" do
      around do |example|
        Dir.mktmpdir do |source|
          Dir.mkdir(File.join(source, "_data"))
          File.write(File.join(source, "_data", "real.json"), JSON.generate({ "smile" => "OK" }))
          File.symlink(File.join(source, "_data", "real.json"), File.join(source, "symbols.json"))
          @source = source
          example.run
        end
      end

      let(:config) { { "source" => @source, "carve" => { "symbols" => "symbols.json" } } }

      it "follows it" do
        expect(converter.carve_symbols).to eq({ "smile" => "OK" })
      end
    end

    context "with a misconfigured map" do
      def converter_for(symbols)
        described_class.new({ "source" => fixtures, "carve" => { "symbols" => symbols } })
      end

      it "raises when the file does not exist" do
        expect { converter_for("nope.json").carve_symbols }
          .to raise_error(ArgumentError, /no such file/)
      end

      it "raises when the file is not valid JSON" do
        expect { converter_for("broken.json").carve_symbols }
          .to raise_error(ArgumentError, /not valid JSON/)
      end

      it "raises when the JSON top level is not an object" do
        expect { converter_for("not-an-object.json").carve_symbols }
          .to raise_error(ArgumentError, /must hold a JSON object/)
      end

      # A value goes into the page RAW, so anything but a String is refused
      # rather than stringified.
      it "raises on a nested mapping" do
        expect { converter_for({ "smile" => { "nested" => "x" } }).carve_symbols }
          .to raise_error(ArgumentError, /value for "smile" must be a string/)
      end

      it "raises on a number, rather than emitting it" do
        expect { converter_for({ "count" => 1 }).carve_symbols }
          .to raise_error(ArgumentError, /value for "count" must be a string/)
      end

      it "raises on a boolean, which is what an unquoted YAML value becomes" do
        expect { converter_for({ "smile" => true }).carve_symbols }
          .to raise_error(ArgumentError, /value for "smile" must be a string/)
      end

      it "raises on a source that is neither a mapping nor a path" do
        expect { converter_for([42]).carve_symbols }
          .to raise_error(ArgumentError, /expected a mapping or a path/)
      end
    end
  end

  describe "carve.heading_shift" do
    def convert_with(carve, source = "= A\n")
      described_class.new({ "carve" => carve }).convert(source)
    end

    it "moves every heading down" do
      expect(convert_with({})).to include("<h1>A</h1>")
      expect(convert_with({ "heading_shift" => 1 })).to include("<h2>A</h2>")
    end

    it "refuses a value outside 0 to 5" do
      [-1, 6, "2"].each do |value|
        expect { convert_with({ "heading_shift" => value }) }.to raise_error(ArgumentError, /heading_shift/)
      end
    end

    it "is named when a site lists the removed extension" do
      %w[heading-level-shift heading_level_shift carve.headingLevelShift].each do |name|
        expect { convert_with({ "extensions" => [name] }) }
          .to raise_error(ArgumentError, /carve\.heading_shift: 1/)
      end
    end
  end

  describe "raw HTML" do
    let(:raw) { "```=html\n<div class=\"x\">raw</div>\n```\n" }

    # U-076, C2-H-050: the Carve 0.2 default escapes raw HTML.
    it "is escaped by default" do
      expect(described_class.new({}).convert(raw)).not_to include(%(<div class="x">raw</div>))
    end

    it "passes through with carve.raw_html" do
      converter = described_class.new({ "carve" => { "raw_html" => true } })
      expect(converter.convert(raw)).to include(%(<div class="x">raw</div>))
    end
  end

  describe "on a 0.1 engine" do
    it "names the missing 0.2 engine instead of failing on a keyword" do
      allow(::Carve).to receive(:respond_to?).and_call_original
      allow(::Carve).to receive(:respond_to?).with(:call).and_return(false)
      expect { described_class.new({}).convert("x\n") }
        .to raise_error(ArgumentError, /needs the Carve 0\.2 carve-lang/)
    end
  end
end
