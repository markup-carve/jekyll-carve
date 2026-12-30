# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Incremental builds after a Carve setting changes" do
  include_context "incremental output site"

  def build(carve, dest: @out)
    site(dest, "carve" => carve).process
  end

  def output(path, dest: @out)
    File.read(File.join(dest, path))
  end

  # Whether a build with these settings leaves the written page alone.
  def skips?(carve, path = "page.html")
    file = File.join(@out, path)
    File.utime(1, 1, file)
    build(carve)
    File.mtime(file) == Time.at(1)
  end

  before { write("page.crv", "---\n---\n= Title\n\n:smile: [x](#nope)\n\n```=html\n<b>raw</b>\n```\n") }

  it "renders unchanged pages again without raw HTML" do
    build({ "raw_html" => true })
    expect(output("page.html")).to include("<b>raw</b>")
    build({ "raw_html" => false })
    expect(output("page.html")).not_to include("<b>raw</b>")
  end

  it "renders unchanged pages again with another heading shift" do
    build({})
    build({ "heading_shift" => 1 })
    expect(output("page.html")).to include("<h2>Title</h2>")
  end

  it "renders unchanged pages again once includes are turned off" do
    write("_includes/frag.crv", "fragment body\n")
    write("page.crv", "---\nrender_with_liquid: false\n---\n{{ _includes/frag.crv }}\n")
    build({ "includes" => true })
    expect(output("page.html")).to include("fragment body")
    build({ "includes" => false })
    expect(output("page.html")).not_to include("fragment body")
  end

  it "renders unchanged pages again with another extension list or inline symbol" do
    build({})
    build({ "extensions" => ["heading-permalinks"] })
    expect(output("page.html")).to include("permalink")
    build({ "symbols" => { "smile" => "SMILE" } })
    expect(output("page.html")).to include("SMILE")
    expect(output("page.html")).not_to include("permalink")
  end

  it "lints unchanged pages once strict lint is turned on" do
    build({ "lint" => false })
    2.times do
      expect { build({ "lint" => "strict" }) }.to raise_error(Jekyll::Errors::FatalException, /lint finding/)
    end
    build({ "lint" => "strict", "lint_rules" => { "broken-fragment-link" => "off" } })
    expect { build({ "lint" => "strict" }) }.to raise_error(Jekyll::Errors::FatalException, /lint finding/)
  end

  it "renders unchanged pages again once with another engine version" do
    build({})
    expect(skips?({})).to be(true)
    stub_const("Carve::VERSION", "0.2.99")
    expect(skips?({})).to be(false)
    expect(skips?({})).to be(true)
  end

  it "renders a page written before settings were recorded once" do
    build({})
    metadata = File.join(@source, ".jekyll-metadata")
    data = Marshal.load(File.binread(metadata))
    data[File.join(@source, "page.crv")]["carve_outputs"].each_value { |record| record.delete("settings") }
    File.binwrite(metadata, Marshal.dump(data))
    expect(skips?({})).to be(false)
    expect(skips?({})).to be(true)
  end

  it "skips unchanged pages while the effective settings stay the same" do
    build({ "extensions" => ["details"] })
    expect(skips?({ "extensions" => ["carve.details"], "raw_html" => false, "heading_shift" => 0,
                    "lint_rules" => { "broken-fragment-link" => "off" } })).to be(true)
  end

  it "renders again when an inline symbol map is reordered, since a page can list it" do
    build({ "symbols" => { "a" => "A", "b" => "B" } })
    expect(skips?({ "symbols" => { "b" => "B", "a" => "A" } })).to be(false)
  end

  it "compares the settings of each destination" do
    other = "#{@out}2"
    [@out, other].each { |dest| build({}, dest: dest) }
    [@out, other].each { |dest| build({ "heading_shift" => 1 }, dest: dest) }
    expect([output("page.html"), output("page.html", dest: other)]).to all(include("<h2>Title</h2>"))
  end

  it "still names an invalid setting" do
    build({})
    allow(Jekyll.logger).to receive(:error)
    expect { build({ "heading_shift" => 9 }) }.to raise_error(ArgumentError, /carve.heading_shift/)
  end

  describe "with a symbol file" do
    let(:carve) { { "symbols" => ["_data/symbols.json", { "ship" => "SHIP" }] } }

    before { write("_data/symbols.json", '{ "smile": "FIRST" }') }

    it "renders pages and documents again when the file changes, then skips them" do
      write("_notes/note.crv", "---\n---\n:smile:\n")
      build(carve)
      expect(output("page.html")).to include("FIRST")
      expect(skips?(carve)).to be(true)
      write("_data/symbols.json", '{ "smile": "SECOND" }')
      build(carve)
      expect([output("page.html"), output("notes/note.html")]).to all(include("SECOND"))
      expect(skips?(carve)).to be(true)
    end

    it "reads the file again on each rebuild of one site" do
      long_lived = site(@out, "carve" => carve)
      long_lived.process
      write("_data/symbols.json", '{ "smile": "SECOND" }')
      long_lived.process
      expect(output("page.html")).to include("SECOND")
    end

    it "renders pages again after an edit made while the first one renders" do
      write("second.crv", "---\n---\n:smile:\n")
      edited = false
      allow(Carve).to receive(:to_html).and_wrap_original do |original, *args, **options|
        write("_data/symbols.json", '{ "smile": "SECOND" }') unless edited
        edited = true
        original.call(*args, **options)
      end
      build(carve)
      expect([output("page.html"), output("second.html")]).to all(include("FIRST"))
      build(carve)
      expect([output("page.html"), output("second.html")]).to all(include("SECOND"))
      expect(skips?(carve)).to be(true)
    end

    it "renders again after an edit to an entry a later source overrides" do
      write("page.crv", "---\n---\n:smile: {{ site.data.symbols.smile }}\n")
      both = { "symbols" => ["_data/symbols.json", { "smile" => "OVERRIDE" }] }
      build(both)
      write("_data/symbols.json", '{ "smile": "SECOND" }')
      build(both)
      expect(output("page.html")).to include("OVERRIDE SECOND")
    end

    it "renders with the map a hook sets before the first page" do
      jekyll = site(@out, "carve" => carve)
      jekyll.process
      write("page.crv", "---\n---\n:smile: again\n")
      jekyll = site(@out, "carve" => carve)
      Jekyll::Hooks.register :pages, :pre_render do |page|
        page.site.config["carve"]["symbols"] = { "smile" => "HOOK" } if page.site.equal?(jekyll)
      end
      jekyll.process
      expect(output("page.html")).to include("HOOK again")
    end

    it "skips unchanged pages after two files changed at once" do
      both = { "symbols" => ["_data/symbols.json", "_data/more.json"] }
      %w[FIRST SECOND].each do |value|
        write("_data/symbols.json", %({ "smile": "#{value}" }))
        write("_data/more.json", %({ "more": "#{value}" }))
        build(both)
      end
      expect(output("page.html")).to include("SECOND")
      expect(skips?(both)).to be(true)
    end

    it "renders a page again when a link to the file is re-pointed" do
      write("_data/other.json", '{ "smile": "OTHER" }')
      link = File.join(@source, "_data/link.json")
      File.symlink("symbols.json", link)
      build({ "symbols" => "_data/link.json" })
      File.delete(link)
      File.symlink("other.json", link)
      build({ "symbols" => "_data/link.json" })
      expect(output("page.html")).to include("OTHER")
    end

    it "settles once the setting is gone and the file is deleted" do
      build(carve)
      File.delete(File.join(@source, "_data/symbols.json"))
      build({})
      expect(output("page.html")).to include(":smile:")
      expect(skips?({})).to be(true)
    end
  end

  describe "shown as an excerpt on a page in another format" do
    let(:shifted) { { "heading_shift" => 1 } }

    before do
      write("_posts/2026-01-01-post.crv", "---\n---\n= Post\n\nMore.\n")
      write("index.html", "---\n---\n{{ site.posts.last.excerpt }}")
    end

    it "renders that page again, then skips it" do
      build({})
      expect(output("index.html")).to include("<h1>Post</h1>")
      build(shifted)
      expect(output("index.html")).to include("<h2>Post</h2>")
      expect(skips?(shifted, "index.html")).to be(true)
    end

    it "renders a document and a layout showing it again" do
      write("_layouts/recent.html", "{{ site.posts.last.excerpt }}")
      write("_notes/note.md", "---\nlayout: recent\n---\nNote\n")
      build({})
      build(shifted)
      expect(output("notes/note.html")).to include("<h2>Post</h2>")
    end

    it "renders a page again that shows it through another excerpt" do
      write("_posts/2026-01-02-outer.html", "---\n---\n{{ site.posts.last.excerpt }}\n\nMore.\n")
      write("index.html", "---\n---\n{{ site.posts.first.excerpt }}")
      build({})
      build(shifted)
      expect(output("index.html")).to include("<h2>Post</h2>")
    end

    it "renders it again for each destination" do
      other = "#{@out}2"
      [@out, other].each { |dest| build({}, dest: dest) }
      [@out, other].each { |dest| build(shifted, dest: dest) }
      expect([output("index.html"), output("index.html", dest: other)]).to all(include("<h2>Post</h2>"))
    end

    it "skips a page that shows none, or no longer does" do
      write("plain.html", "---\n---\nPlain")
      build({})
      write("index.html", "---\n---\nNo excerpt")
      build({})
      expect(skips?(shifted, "plain.html")).to be(true)
      expect(skips?({}, "index.html")).to be(true)
    end

    it "renders it again when a symbol file changes" do
      write("_data/symbols.json", '{ "smile": "FIRST" }')
      write("_posts/2026-01-01-post.crv", "---\n---\n:smile:\n\nMore.\n")
      symbols = { "symbols" => "_data/symbols.json" }
      build(symbols)
      write("_data/symbols.json", '{ "smile": "SECOND" }')
      build(symbols)
      expect(output("index.html")).to include("SECOND")
    end
  end

  describe "in a hook" do
    # What the hook sets, as a plugin reading its own file or environment would.
    def hooked(owner, event, jekyll = site(@out, "carve" => {}))
      Jekyll::Hooks.register(owner, event) do |item, *|
        built = item.is_a?(Jekyll::Site) ? item : item.site
        built.config["carve"]["heading_shift"] = @shift if built.equal?(jekyll)
      end
      jekyll
    end

    %i[after_reset post_read pre_render].each do |event|
      it "renders unchanged pages again when site #{event} sets another value" do
        [1, 2].each do |shift|
          @shift = shift
          hooked(:site, event).process
        end
        expect(output("page.html")).to include("<h3>Title</h3>")
      end
    end

    it "renders unchanged pages again when a page hook sets another value" do
      [1, 2].each do |shift|
        @shift = shift
        hooked(:pages, :pre_render).process
      end
      expect(output("page.html")).to include("<h3>Title</h3>")
    end

    it "renders unchanged pages again on each rebuild of one site" do
      jekyll = hooked(:pages, :pre_render)
      [1, 1, 2].each do |shift|
        @shift = shift
        jekyll.process
      end
      expect(output("page.html")).to include("<h3>Title</h3>")
    end

    it "renders a page again whose excerpt was rendered with another value" do
      write("_posts/2026-01-01-post.crv", "---\n---\n= Post\n\nMore.\n")
      write("index.html", "---\n---\n{{ site.posts.last.excerpt }}")
      [1, 2].each do |shift|
        @shift = shift
        hooked(:pages, :pre_render).process
      end
      expect(output("index.html")).to include("<h3>Post</h3>")
    end

    it "renders pages once more after the hook is gone, then skips them" do
      @shift = 1
      hooked(:pages, :pre_render).process
      build({})
      expect(output("page.html")).to include("<h1>Title</h1>")
      expect(skips?({})).to be(true)
    end

    it "renders unchanged pages again when a page hook changes a list in place" do
      %w[details heading-permalinks].each do |name|
        jekyll = site(@out, "carve" => { "extensions" => [] })
        Jekyll::Hooks.register(:pages, :pre_render) do |page|
          page.site.config["carve"]["extensions"].replace([name]) if page.site.equal?(jekyll)
        end
        jekyll.process
      end
      expect(output("page.html")).to include("permalink")
    end

    it "skips unchanged pages when the hook sets the configured value" do
      @shift = 0
      hooked(:pages, :pre_render).process
      expect(skips?({})).to be(true)
    end

    it "renders a page again when the configuration catches up with the hook" do
      @shift = 1
      hooked(:pages, :pre_render, site(@out, "carve" => { "heading_shift" => 0 })).process
      @shift = 2
      hooked(:pages, :pre_render, site(@out, "carve" => { "heading_shift" => 1 })).process
      expect(output("page.html")).to include("<h3>Title</h3>")
    end

    it "renders pages again on a reused site after a hook of high priority" do
      jekyll = site(@out, "carve" => {})
      Jekyll::Hooks.register(:pages, :pre_render, priority: :high) do |page|
        page.site.config["carve"]["heading_shift"] = @shift if page.site.equal?(jekyll)
      end
      [1, 2].each do |shift|
        @shift = shift
        jekyll.process
      end
      expect(output("page.html")).to include("<h3>Title</h3>")
    end

    it "records the symbol map that a page was rendered with" do
      write("_posts/2026-01-01-post.crv", "---\n---\n:smile:\n")
      write("page.crv", "---\n---\n:smile:\n")
      jekyll = site(@out, "carve" => { "symbols" => { "smile" => "FIRST" } })
      Jekyll::Hooks.register(:pages, :pre_render) do |page|
        page.site.config["carve"]["symbols"] = { "smile" => "SECOND" } if page.site.equal?(jekyll)
      end
      jekyll.process
      expect(output("page.html")).to include("FIRST")
      build({ "symbols" => { "smile" => "SECOND" } })
      expect(output("page.html")).to include("SECOND")
    end
  end

  describe "on a reused site" do
    it "builds a first Carve page added later" do
      File.rename(File.join(@source, "page.crv"), File.join(@source, "page.txt"))
      write("index.html", "---\n---\nPlain")
      jekyll = site(@out, "carve" => {})
      jekyll.process
      write("late.crv", "---\n---\n= Late\n")
      jekyll.process
      expect(output("late.html")).to include("<h1>Late</h1>")
    end

    it "renders pages again when the symbol map changes its order" do
      write("page.crv", "---\n---\n{% for symbol in site.carve.symbols %}{{ symbol[0] }}{% endfor %}\n")
      jekyll = site(@out, "carve" => { "symbols" => { "a" => "A", "b" => "B" } })
      jekyll.process
      expect(output("page.html")).to include("ab")
      jekyll.config["carve"]["symbols"] = { "b" => "B", "a" => "A" }
      jekyll.process
      expect(output("page.html")).to include("ba")
    end
  end

  it "keeps the last writer of a path that a page with an excerpt shares" do
    write("_posts/2026-01-01-post.crv", "---\n---\n= Post\n\nMore.\n")
    write("index.html", "---\n---\n{{ site.posts.last.excerpt }}")
    write("_notes/note.md", "---\npermalink: /\n---\nNote\n")
    [{}, { "heading_shift" => 1 }].each do |carve|
      build(carve)
      expect(output("index.html")).to include("Note")
    end
  end

  it "renders the next page at a path once after a page with an excerpt left it" do
    write("_posts/2026-01-01-post.crv", "---\n---\n= Post\n\nMore.\n")
    write("old.html", "---\npermalink: /x.html\n---\n{{ site.posts.last.excerpt }}")
    build({})
    File.rename(File.join(@source, "old.html"), File.join(@source, "_old.html"))
    write("new.md", "---\npermalink: /x.html\n---\nNew\n")
    build({ "heading_shift" => 1 })
    expect(output("x.html")).to include("New")
    expect(skips?({ "heading_shift" => 1 }, "x.html")).to be(true)
  end

  it "keeps a hook's value out of the configuration after a failed build" do
    jekyll = site(@out, "carve" => {})
    Jekyll::Hooks.register(:pages, :pre_render) do |page|
      page.site.config["carve"]["heading_shift"] = @shift if page.site.equal?(jekyll)
    end
    failing = true
    Jekyll::Hooks.register(:site, :post_render) { |built| raise "stop" if failing && built.equal?(jekyll) }
    @shift = 1
    expect { jekyll.process }.to raise_error("stop")
    failing = false
    jekyll.process
    @shift = 2
    jekyll.process
    expect(output("page.html")).to include("<h3>Title</h3>")
  end
end
