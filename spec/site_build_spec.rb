# frozen_string_literal: true

require "tmpdir"

require "jekyll-carve"

# A real `Jekyll::Site#process` with includes on. Jekyll hands a page over with
# a path relative to the site source and a collection document with an absolute
# one; the engine needs an absolute source path, so both have to be resolved.
RSpec.describe "Carve includes in a site build" do
  around do |example|
    Dir.mktmpdir("jekyll-carve-site") do |dir|
      @dir = dir
      Dir.chdir(Dir.tmpdir) { example.run }
    end
  ensure
    Jekyll::Carve::Rendering.clear
  end

  def write(relative, body)
    path = File.join(@dir, "src", relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  def output(relative)
    File.read(File.join(@dir, "out", relative))
  end

  def build(carve, incremental: false)
    config = Jekyll.configuration(
      "incremental" => incremental,
      "source" => File.join(@dir, "src"),
      "destination" => File.join(@dir, "out"),
      "quiet" => true,
      "collections" => { "notes" => { "output" => true } },
      "carve" => { "includes" => true }.merge(carve)
    )
    Jekyll::Site.new(config).process
  end

  before do
    write("_includes/frag.crv", "fragment body\n")
    write("sub/frag.crv", "nested fragment\n")
    write("index.crv", "---\ntitle: Orchard\n---\n\n= Orchard\n")
    write("with.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    write("sub/page.crv", "---\nrender_with_liquid: false\n---\n\n{{ frag.crv }}\n")
    write("_notes/note.crv", "---\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    write("_posts/2026-01-01-post.crv", "---\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
  end

  it "builds pages, subdirectory pages, collection documents and posts" do
    build({})
    expect(output("index.html")).to include("<h1", "Orchard")
    expect(output("with.html")).to include("fragment body")
    expect(output("sub/page.html")).to include("nested fragment")
    expect(output("notes/note.html")).to include("fragment body")
    expect(output("2026/01/01/post.html")).to include("fragment body")
  end

  it "lints the same pages with includes on" do
    expect { build({ "lint" => "strict" }) }.not_to raise_error
    expect(output("sub/page.html")).to include("nested fragment")
  end

  it "locates a lint finding in a subdirectory page past its front matter" do
    warnings = []
    allow(Jekyll.logger).to receive(:warn) { |topic, message| warnings << "#{topic} #{message}" }
    write("sub/lint.crv", "---\ntitle: T\n---\n\nText.\n\n[x](#nope)\n")
    build({ "lint" => true })
    expect(warnings.grep(/broken-fragment-link/)).to eq([
      "Carve lint: sub/lint.crv:7:1: broken-fragment-link: " \
      "Link to \"#nope\" matches no id in this document, so the link goes nowhere.",
    ])
  end

  it "resolves a page by its file, not a front matter path" do
    write("sub/moved.crv", "---\npath: moved.crv\nrender_with_liquid: false\n---\n\n{{ frag.crv }}\n")
    build({})
    expect(output("sub/moved.html")).to include("nested fragment")
  end

  it "survives a second incremental build over cyclic includes" do
    write("self.crv", "---\nrender_with_liquid: false\n---\n\n{{ self.crv }}\n")
    write("a.crv", "---\nrender_with_liquid: false\n---\n\n{{ b.crv }}\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\n{{ a.crv }}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
    expect(output("with.html")).to include("fragment body")
  end

  it "rebuilds a page once an edit ends its include cycle" do
    write("a.crv", "---\nrender_with_liquid: false\n---\n\nalpha\n\n{{ b.crv }}\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta\n\n{{ a.crv }}\n")
    build({}, incremental: true)
    build({}, incremental: true)
    expect(output("a.html")).to include("alpha", "beta")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nomega\n")
    later = Time.now + 60
    File.utime(later, later, File.join(@dir, "src", "b.crv"))
    build({}, incremental: true)
    expect(output("b.html")).to include("omega")
    expect(output("a.html")).to include("alpha", "omega")
  end

  it "survives a cycle a Liquid include closes after Carve rendered" do
    write("a.crv", "---\nrender_with_liquid: false\n---\n\n{{ b.crv }}\n")
    write("b.crv", "---\n---\n\n{% include_relative a.crv %}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
  end

  it "still refuses an include that escapes the root" do
    File.write(File.join(@dir, "outside.crv"), "UNCONTAINED BODY\n")
    write("escape.crv", "---\nrender_with_liquid: false\n---\n\n{{ ../outside.crv }}\n")
    build({})
    expect(output("escape.html")).to include("{{ ../outside.crv }}")
    expect(output("escape.html")).not_to include("UNCONTAINED BODY")
  end
end
