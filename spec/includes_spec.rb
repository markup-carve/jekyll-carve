# frozen_string_literal: true

require "tmpdir"

require "jekyll-carve"

# Include expansion, contained to a root the site names.
#
# `Jekyll::Converter#convert` sees a String and nothing else, so the page a body
# came from arrives through the `:pre_render` hook. These drive that seam
# directly rather than through a full site build: what is under test is which
# identity and which root reach the engine, not Jekyll's rendering order.
RSpec.describe "Carve includes" do
  subject(:converter) { Jekyll::Carve::Converter.new(config) }

  let(:root) { @root }
  let(:config) do
    { "source" => File.join(@root, "site"),
      "carve" => { "includes" => true } }
  end

  around do |example|
    Dir.mktmpdir("jekyll-carve-inc") do |dir|
      @root = dir
      FileUtils.mkdir_p(File.join(dir, "site", "sub"))
      FileUtils.mkdir_p(File.join(dir, "outside"))
      write("site/sub/frag.crv", "fragment with :crv:\n")
      write("outside/secret.crv", "UNCONTAINED BODY\n")
      example.run
    end
  ensure
    Jekyll::Carve::Rendering.clear
  end

  def write(relative, body)
    path = File.join(@root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    path
  end

  # A stand-in for the Jekyll page the hook hands over: `convert` reads only
  # `path`, `relative_path` and `site` from it.
  def page(relative, body, site: nil)
    path = write(File.join("site", relative), body)
    double = Struct.new(:path, :relative_path, :site)
    double.new(path, relative, site)
  end

  def render(relative, body, site: nil)
    Jekyll::Carve::Rendering.with(page(relative, body, site: site))
    converter.convert(body)
  ensure
    Jekyll::Carve::Rendering.clear
  end

  describe "heading shift with includes" do
    let(:config) do
      { "source" => File.join(@root, "site"),
        "carve" => { "includes" => true, "heading_shift" => 1 } }
    end

    it "passes the setting through the include render" do
      expect(render("index.crv", "# Hi\n")).to include("<h2")
    end
  end

  describe "the switch" do
    it "leaves a directive literal while includes are off" do
      plain = Jekyll::Carve::Converter.new("source" => File.join(root, "site"))
      Jekyll::Carve::Rendering.with(page("index.crv", "{{ sub/frag.crv }}\n"))
      html = plain.convert("{{ sub/frag.crv }}\n")
      expect(html).to include("{{ sub/frag.crv }}")
    end

    it "takes a boolean only, so a quoted false does not turn includes on" do
      ["false", "true", 1].each do |value|
        config["carve"]["includes"] = value
        expect { render("index.crv", "{{ sub/frag.crv }}\n") }
          .to raise_error(ArgumentError, /carve\.includes: expected true or false/)
      end
    end

    it "expands the directive once the site asks" do
      expect(render("index.crv", "{{ sub/frag.crv }}\n")).to include("fragment")
    end

    it "leaves a directive literal when no page is being rendered" do
      html = converter.convert("{{ sub/frag.crv }}\n")
      expect(html).to include("{{ sub/frag.crv }}")
    end

    context "on an engine before carve-lang 0.1.4" do
      around do |example|
        original = ::Carve.respond_to?(:to_html_with_includes) && ::Carve.method(:to_html_with_includes)
        ::Carve.singleton_class.send(:remove_method, :to_html_with_includes) if original
        begin
          example.run
        ensure
          ::Carve.define_singleton_method(:to_html_with_includes, original) if original
        end
      end

      it "names the upgrade instead of raising NoMethodError" do
        expect { render("index.crv", "{{ sub/frag.crv }}\n") }
          .to raise_error(ArgumentError, /carve\.includes: .*upgrade it to 0\.1\.4 or later/)
      end

      it "still renders a page while includes are off" do
        plain = Jekyll::Carve::Converter.new("source" => File.join(root, "site"))
        Jekyll::Carve::Rendering.with(page("index.crv", "plain text\n"))
        expect(plain.convert("plain text\n")).to include("<p>plain text</p>")
      end
    end
  end

  describe "the root" do
    it "defaults to the site source" do
      expect(converter.include_root).to eq(File.expand_path(File.join(root, "site")))
    end

    it "is nil while the switch is off" do
      plain = Jekyll::Carve::Converter.new("source" => File.join(root, "site"))
      expect(plain.include_root).to be_nil
    end

    it "hands a configured value to the engine as written" do
      config["carve"]["include_root"] = "somewhere"
      expect(converter.include_root).to eq("somewhere")
    end

    it "lets the engine refuse a relative root" do
      config["carve"]["include_root"] = "somewhere"
      expect { render("index.crv", "{{ sub/frag.crv }}\n") }
        .to raise_error(ArgumentError, /absolute/)
    end

    it "is not blamed for an unknown extension" do
      config["carve"]["extensions"] = ["badname"]
      expect { render("index.crv", "x\n") }.to raise_error(ArgumentError, /\Aoption extensions: badname/)
    end

    it "is not blamed for a missing symbol file" do
      config["carve"]["symbols"] = "bad.json"
      expect { render("index.crv", "x\n") }.to raise_error(ArgumentError, /\Acarve\.symbols: no such file/)
    end

    it "is named when it cannot be read" do
      config["carve"]["include_root"] = File.join(root, "site", "index.crv")
      expect { render("index.crv", "x\n") }.to raise_error(ArgumentError, /\Acarve\.include_root: /)
    end

    it "is not the site source for an invalid value" do
      [false, "", 1].each do |value|
        config["carve"]["include_root"] = value
        expect { converter.include_root }.to raise_error(ArgumentError, /carve\.include_root: expected an absolute path/)
      end
      config["carve"]["include_root"] = nil
      expect(converter.include_root).to eq(File.expand_path(File.join(root, "site")))
    end

    it "widens containment when a root above the source is named" do
      config["carve"]["include_root"] = root
      expect(render("index.crv", "{{ ../outside/secret.crv }}\n"))
        .to include("UNCONTAINED BODY")
    end
  end

  describe "denials" do
    it "does not expand a target outside the root" do
      expect(render("index.crv", "{{ ../outside/secret.crv }}\n"))
        .not_to include("UNCONTAINED BODY")
    end

    # 0.1 spec I7 collapsed both causes into include-unresolved; Carve 0.2
    # reports one code per cause (C2-N-061).
    it "reports one warning for a refusal and for a missing file alike" do
      messages = capture_warnings do
        render("index.crv", "{{ ../outside/secret.crv }}\n\n{{ nope.crv }}\n")
      end
      expect(messages.length).to eq(2)
      expect(messages.join).to include("include-outside-root").and include("include-not-found")
    end

    it "keeps the denial class off the page warning" do
      messages = capture_warnings { render("index.crv", "{{ ../outside/secret.crv }}\n") }
      expect(messages.join).to include("include-outside-root")
    end

    it "still reports the denial class for the build log" do
      messages = capture_warnings do
        render("index.crv", "{{ ../outside/secret.crv }}\n\n{{ nope.crv }}\n")
      end
      expect(messages.join).to include("outside-root")
      expect(messages.join).to include("not-found")
    end

    it "names the page that asked" do
      messages = capture_warnings { render("guide.crv", "{{ nope.crv }}\n") }
      expect(messages.first).to include("guide.crv")
      expect(messages.first).to include("include-not-found") # C2-N-061
    end

    it "reports no host path" do
      messages = capture_warnings { render("sub/page.crv", "{{ nope.crv }}\n") }
      expect(messages.join).not_to include(root)
    end
  end

  describe "what the engine is asked to do" do
    it "resolves a path against the page that wrote it" do
      expect(render("sub/page.crv", "{{ frag.crv }}\n")).to include("fragment")
    end

    it "resolves a nested path against the including file" do
      write("site/sub/deep/inner.crv", "inner text\n")
      write("site/sub/frag.crv", "{{ deep/inner.crv }}\n")
      expect(render("index.crv", "{{ sub/frag.crv }}\n")).to include("inner text")
    end

    # C2-N-002: there is no inline include in 0.2, so each directive is on its
    # own block line.
    it "degrades a cycle instead of hanging" do
      write("site/a.crv", "A\n\n{{ b.crv }}\n")
      write("site/b.crv", "B\n\n{{ a.crv }}\n")
      messages = capture_warnings { @html = render("index.crv", "{{ a.crv }}\n") }
      expect(@html).to include("<p>A</p>").and include("<p>B</p>")
      expect(messages.join).to include("include-cycle")
    end

    it "carries the symbol map into an included child" do
      config["carve"]["symbols"] = { "crv" => "CARVE" }
      html = render("index.crv", "{{ sub/frag.crv }}\n")
      expect(html).to include("CARVE")
      expect(html).not_to include(":crv:")
    end

    it "carries the extension set into an included child" do
      write("site/sub/frag.crv", "# Child\n")
      config["carve"]["extensions"] = ["heading_permalinks"]
      expect(render("index.crv", "{{ sub/frag.crv }}\n")).to include("permalink")
    end
  end

  describe "regeneration" do
    let(:regenerator) { FakeRegenerator.new }
    let(:site) { Struct.new(:regenerator).new(regenerator) }

    it "records a resolved target against the page" do
      document = page("index.crv", "{{ sub/frag.crv }}\n", site: site)
      Jekyll::Carve::Rendering.with(document)
      converter.convert("{{ sub/frag.crv }}\n")
      expect(regenerator.recorded).to eq(
        [[document.path, File.join(File.expand_path(File.join(root, "site")), "sub/frag.crv")]]
      )
    end

    it "records nothing for a target it could not read" do
      document = page("index.crv", "{{ nope.crv }}\n", site: site)
      Jekyll::Carve::Rendering.with(document)
      capture_warnings { converter.convert("{{ nope.crv }}\n") }
      expect(regenerator.recorded).to be_empty
    end
  end

  class FakeRegenerator
    attr_reader :recorded

    def initialize
      @recorded = []
    end

    def add_dependency(path, target)
      @recorded << [path, target]
    end
  end

  def capture_warnings(&block)
    capture_log(:warn, &block)
  end

  def capture_debug(&block)
    capture_log(:debug, &block)
  end

  # Jekyll's logger writes through a writer object; replacing it is what makes
  # one level readable on its own. Driving each level separately keeps a
  # message that landed at the wrong one from counting.
  def capture_log(level)
    captured = []
    writer = Jekyll.logger.writer
    recorder = Object.new
    recorder.define_singleton_method(:level) { 0 }
    recorder.define_singleton_method(:level=) { |_| }
    %i[debug info warn error].each do |name|
      recorder.define_singleton_method(name) do |message|
        captured << message if name == level
      end
    end
    previous = Jekyll.logger.level
    Jekyll.logger.instance_variable_set(:@writer, recorder)
    Jekyll.logger.log_level = :debug
    yield
    captured
  ensure
    Jekyll.logger.instance_variable_set(:@writer, writer)
    Jekyll.logger.log_level = previous
  end
end
