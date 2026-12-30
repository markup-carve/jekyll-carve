# frozen_string_literal: true

require "tmpdir"

require "jekyll-carve"

RSpec.describe "carve.lint" do
  subject(:converter) { Jekyll::Carve::Converter.new(config) }

  let(:carve) { { "lint" => true } }
  let(:config) { { "source" => @root, "carve" => carve } }
  let(:warnings) { [] }

  around do |example|
    Dir.mktmpdir("jekyll-carve-lint") do |dir|
      @root = dir
      example.run
    end
  ensure
    Jekyll::Carve::Rendering.clear
  end

  before do
    allow(Jekyll.logger).to receive(:warn) { |topic, message| warnings << "#{topic} #{message}" }
  end

  def write(relative, body)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    path
  end

  def render(relative, front_matter, body)
    path = write(relative, "#{front_matter}#{body}")
    Jekyll::Carve::Rendering.with(Struct.new(:path, :relative_path, :site).new(path, relative, nil))
    converter.convert(body)
  ensure
    Jekyll::Carve::Rendering.clear
  end

  it "is off by default" do
    Jekyll::Carve::Converter.new({}).convert("[x](#nope)\n")
    expect(warnings).to be_empty
  end

  it "logs a finding at its line in the file, past the front matter" do
    render("page.crv", "---\ntitle: T\n---\n", "Text.\n\n[x](#nope)\n")
    expect(warnings).to eq([
      "Carve lint: page.crv:6:1: broken-fragment-link: " \
      "Link to \"#nope\" matches no id in this document, so the link goes nowhere.",
    ])
  end

  it "locates findings on any line, counting characters" do
    render("page.crv", "---\n---\n", "[a](#nope)\n\nÄé [b](#nope) [c](#nope)\n\n\n[d](#nope)")
    expect(warnings.map { |warning| warning[/page\.crv:\d+:\d+/] })
      .to eq(%w[page.crv:3:1 page.crv:5:4 page.crv:5:15 page.crv:8:1])
  end

  it "still renders the page" do
    html = render("page.crv", "---\n---\n", "[x](#nope)\n")
    expect(html).to include("<a")
  end

  it "lints with the configured extensions" do
    carve["extensions"] = ["no-such-extension"]
    expect { converter.convert("x\n") }.to raise_error(ArgumentError)
  end

  it "lints a page whose site enables an extension" do
    carve["extensions"] = ["details"]
    expect { converter.convert("::: details\nBody\n:::\n") }.not_to raise_error
  end

  it "refuses an unknown setting" do
    carve["lint"] = "loud"
    expect { converter.convert("x\n") }.to raise_error(ArgumentError, /carve.lint/)
  end

  describe "carve.lint_rules" do
    it "turns a style rule on by mapping" do
      carve["lint_rules"] = { "heading-marker-mixed" => "on" }
      converter.convert("= A\n\n# B\n")
      expect(warnings).to eq([
        "Carve lint: (no page):1:1: heading-marker-mixed: " \
        "This document mixes the two heading markers. carve fmt rewrites the hash to the equals sign.",
      ])
    end

    it "reads a YAML boolean as on or off" do
      carve["lint_rules"] = { "heading-marker-mixed" => true, "broken-fragment-link" => false }
      converter.convert("= A\n\n# B\n\n[x](#nope)\n")
      expect(warnings.join("\n")).to include("heading-marker-mixed")
      expect(warnings.join("\n")).not_to include("broken-fragment-link")
    end

    it "turns each rule of a list on" do
      carve["lint_rules"] = %w[heading-marker-mixed thematic-break-spelling]
      converter.convert("= A\n\n# B\n\n---\n")
      expect(warnings.join("\n")).to include("heading-marker-mixed").and include("thematic-break-spelling")
    end

    it "turns a default rule off" do
      carve["lint_rules"] = { "broken-fragment-link" => "off" }
      converter.convert("[x](#nope)\n")
      expect(warnings).to be_empty
    end

    it "does not count a rule turned off under strict" do
      carve.update("lint" => "strict", "lint_rules" => { "include-no-resolver" => "off" })
      converter.convert("{{ part.crv }}\n")
      expect(warnings).to be_empty
      expect { converter.check_lint! }.not_to raise_error
    end

    # carve-lang 0.2.4 refuses a parse code in `rules`.
    it "keeps parse codes from the engine's rules" do
      seen = []
      allow(Carve).to receive(:lint).and_wrap_original do |lint, source, **options|
        seen << options[:rules]
        lint.call(source, **options)
      end
      carve["lint_rules"] = { "include-no-resolver" => "off", "duplicate-id" => "on", "heading-marker-mixed" => "on" }
      converter.convert("{{ part.crv }}\n")
      expect(warnings).to be_empty
      expect(seen).to eq([{ "heading-marker-mixed" => "on" }] * 2)
    end

    it "names an unknown rule the same for each engine wording" do
      allow(Carve).to receive(:lint).and_raise(
        Carve::EngineError.new("name" => "option", "category" => "option", "status" => 2,
                               "message" => "option rules: invalid rule no-such-rule"),
      )
      carve["lint_rules"] = ["no-such-rule"]
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, "carve.lint_rules: unknown rule no-such-rule")
    end

    it "is ignored while lint is off" do
      carve.update("lint" => false, "lint_rules" => { "no-such-rule" => "on" })
      expect { converter.convert("= A\n\n# B\n") }.not_to raise_error
      expect(warnings).to be_empty
    end

    it "refuses an unknown rule id" do
      carve["lint_rules"] = { "no-such-rule" => "on" }
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, "carve.lint_rules: unknown rule no-such-rule")
    end

    it "refuses a state other than on or off" do
      carve["lint_rules"] = { "heading-marker-mixed" => "error" }
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, /carve.lint_rules: "heading-marker-mixed": expected on or off/)
    end

    it "is checked at the end of a build that converted no page" do
      carve["lint_rules"] = ["no-such-rule"]
      expect { converter.check_lint! }.to raise_error(ArgumentError, /unknown rule no-such-rule/)
    end

    it "refuses a value of another shape" do
      carve["lint_rules"] = "heading-marker-mixed"
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, /expected a mapping of rule ids/)
    end
  end

  describe "carve.lint_platforms" do
    it "checks the platform rules for a named platform" do
      carve["lint_platforms"] = ["github"]
      converter.convert("See #333\n")
      expect(warnings.join("\n")).to include("platform-issue-reference")
    end

    it "leaves the platform rules silent without one" do
      converter.convert("See #333\n")
      expect(warnings).to be_empty
    end

    it "refuses an unknown platform" do
      carve["lint_platforms"] = ["bogus"]
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, "carve.lint_platforms: unknown platform bogus")
    end

    it "refuses a value that is not a list" do
      carve["lint_platforms"] = "github"
      expect { converter.convert("x\n") }.to raise_error(ArgumentError, /carve.lint_platforms: expected a list/)
    end
  end

  describe "with includes" do
    let(:carve) { { "lint" => true, "includes" => true } }

    it "names an included file and its own position" do
      write("part.crv", "é [b](#gone)\n")
      render("index.crv", "---\n---\n", "{{ part.crv }}\n")
      expect(warnings).to include(a_string_starting_with("Carve lint: index.crv (part.crv:1:3): broken-fragment-link"))
    end

    it "reads an included file once for all its findings" do
      path = write("part.crv", "[a](#gone)\n\n[b](#gone)\n\n[c](#gone)\n")
      expect(File).to receive(:read).with(path, encoding: "utf-8").once.and_call_original
      allow(File).to receive(:read).and_call_original
      render("index.crv", "---\n---\n", "{{ part.crv }}\n")
      expect(warnings.grep(/part\.crv:\d+:1/).size).to eq(3)
    end

    it "does not log an include warning twice" do
      render("index.crv", "---\n---\n", "{{ missing.crv }}\n")
      expect(warnings.grep(/include-not-found/).size).to eq(1) # C2-N-061
    end

    it "logs a lint-channel include finding the include pass does not" do
      render("index.crv", "---\n---\n", "{.x}\n{{ missing.crv }}\n")
      expect(warnings.grep(/include-attributes-unused/).size).to eq(1)
      expect(warnings.grep(/include-not-found/).size).to eq(1)
    end

    it "logs an enabled include finding the include pass dropped at its cap" do
      carve.update("lint" => "strict", "lint_rules" => { "include-not-found" => "off" })
      write("part.crv", "{{ missing.crv }}\n")
      render("index.crv", "---\n---\n", ("{{ part.crv }}\n\n" * 101) + "{{ ../outside.crv }}\n")
      expect(warnings.grep(/include-outside-root/).size).to eq(1)
    end

    it "silences an include warning turned off" do
      carve["lint_rules"] = { "include-not-found" => "off" }
      render("index.crv", "---\n---\n", "{{ missing.crv }}\n")
      expect(warnings).to be_empty
    end

    it "fails strict when rules turned off fill the include warning limit" do
      carve.update("lint" => "strict", "lint_rules" => { "include-not-found" => "off" })
      body = (1..100).map { |i| "{{ m#{i}.crv }}\n\n" }.join + "{{ ../outside.crv }}\n"
      render("index.crv", "---\n---\n", body)
      expect { converter.check_lint! }.to raise_error(Jekyll::Errors::FatalException, /1 lint finding/)
    end

    it "fails strict when a cycle hides past the include warning limit" do
      carve.update("lint" => "strict", "lint_rules" => { "include-not-found" => "off" })
      body = (1..100).map { |i| "{{ m#{i}.crv }}\n\n" }.join + "{{ index.crv }}\n"
      render("index.crv", "---\n---\n", body)
      expect { converter.check_lint! }.to raise_error(Jekyll::Errors::FatalException, /1 lint finding/)
    end

    it "passes strict when an uncapped include notice passes the limit" do
      carve.update("lint" => "strict", "lint_rules" => { "include-heading-clamp" => "off" })
      write("part.crv", "###### h\n\n" * 101)
      render("index.crv", "---\n---\n", "{{ part.crv @shift:1 }}\n")
      expect(warnings).to be_empty
      expect { converter.check_lint! }.not_to raise_error
    end

    it "passes strict when lint deduplicates repeated include warnings" do
      carve.update("lint" => "strict", "lint_rules" => { "include-not-found" => "off" })
      write("part.crv", "{{ missing.crv }}\n")
      render("index.crv", "---\n---\n", "{{ part.crv }}\n\n" * 101)
      expect { converter.check_lint! }.not_to raise_error
    end

    it "passes strict when a rule turned off stays under the include warning limit" do
      carve.update("lint" => "strict", "lint_rules" => { "include-not-found" => "off" })
      body = "{{ missing.crv }}\n\n" + ("``` =tex\nx\n```\n\n" * 101)
      render("index.crv", "---\n---\n", body)
      expect { converter.check_lint! }.not_to raise_error
    end

    it "rereads the rules after a reset" do
      carve["lint_rules"] = { "broken-fragment-link" => false }
      converter.convert("[x](#nope)\n")
      carve["lint_rules"]["broken-fragment-link"] = true
      converter.reset_lint
      converter.convert("[x](#nope)\n")
      expect(warnings.grep(/broken-fragment-link/).size).to eq(1)
    end

    it "applies the rules to an included file" do
      carve["lint_rules"] = { "heading-marker-mixed" => "on" }
      write("part.crv", "= A\n\n# B\n")
      render("index.crv", "---\n---\n", "{{ part.crv }}\n")
      expect(warnings).to include(a_string_starting_with("Carve lint: index.crv (part.crv:1:1): heading-marker-mixed"))
    end
  end

  describe "strict" do
    let(:carve) { { "lint" => "strict" } }

    it "fails the build once a finding was counted" do
      converter.convert("[x](#nope)\n")
      expect { converter.check_lint! }.to raise_error(Jekyll::Errors::FatalException, /1 lint finding/)
    end

    it "passes a clean build" do
      converter.convert("# Title\n")
      expect { converter.check_lint! }.not_to raise_error
    end

    it "starts each build from zero" do
      converter.convert("[x](#nope)\n")
      converter.reset_lint
      expect { converter.check_lint! }.not_to raise_error
    end

    it "does not fail a build where lint only warns" do
      warn_only = Jekyll::Carve::Converter.new("carve" => { "lint" => true })
      warn_only.convert("[x](#nope)\n")
      expect { warn_only.check_lint! }.not_to raise_error
    end
  end
end
