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

  def build(carve, incremental: false, extra: {})
    config = Jekyll.configuration(
      {
        "incremental" => incremental,
        "source" => File.join(@dir, "src"),
        "destination" => File.join(@dir, "out"),
        "quiet" => true,
        "collections" => { "notes" => { "output" => true } },
        "carve" => { "includes" => true }.merge(carve)
      }.merge(extra)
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

  it "resolves a theme asset page from the theme root" do
    theme = File.join(@dir, "theme")
    FileUtils.mkdir_p(File.join(theme, "assets"))
    File.write(File.join(theme, "assets", "page.crv"),
               "---\nrender_with_liquid: false\n---\n\n{{ frag.crv }}\n")
    File.write(File.join(theme, "assets", "frag.crv"), "theme fragment\n")
    write("assets/frag.crv", "site fragment\n")
    config = Jekyll.configuration("source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
                                  "quiet" => true, "carve" => { "includes" => true, "include_root" => @dir })
    site = Jekyll::Site.new(config)
    site.reset
    site.read
    allow(site).to receive(:theme).and_return(instance_double(Jekyll::Theme, root: theme))
    site.pages << Jekyll::Page.new(site, theme, "assets", "page.crv")
    site.render
    site.write
    expect(output("assets/page.html")).to include("theme fragment")
  end

  it "files a theme page's include dependency under Jekyll's page key" do
    theme = File.join(@dir, "theme")
    FileUtils.mkdir_p(File.join(theme, "assets"))
    File.write(File.join(theme, "assets", "page.crv"),
               "---\nrender_with_liquid: false\n---\n\n{{ frag.crv }}\n")
    File.write(File.join(theme, "assets", "frag.crv"), "theme fragment\n")
    write("assets/page.crv", "a static file of the same name\n")
    config = Jekyll.configuration("source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
                                  "quiet" => true, "incremental" => true,
                                  "carve" => { "includes" => true, "include_root" => @dir })
    site = Jekyll::Site.new(config)
    site.reset
    site.read
    allow(site).to receive(:theme).and_return(instance_double(Jekyll::Theme, root: theme))
    page = Jekyll::Page.new(site, theme, "assets", "page.crv")
    site.pages << page
    site.regenerator.regenerate?(page)
    site.render
    key = File.join(@dir, "src", "assets", "page.crv")
    expect(site.regenerator.metadata.dig(key, "deps")).to eq([File.join(theme, "assets", "frag.crv")])
  end

  it "survives a second incremental build over a self-include" do
    write("self.crv", "---\nrender_with_liquid: false\n---\n\n{{ self.crv }}\n")
    write("_notes/self.crv", "---\nrender_with_liquid: false\n---\n\n{{ self.crv }}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
  end

  # Push an edit past Jekyll's mtime comparison, whatever the file system's resolution.
  def touch_later(relative)
    path = File.join(@dir, "src", relative)
    later = File.mtime(path) + 10
    File.utime(later, later, path)
  end

  def age_output(relative)
    path = File.join(@dir, "out", relative)
    File.utime(Time.at(0), Time.at(0), path)
  end

  def output_aged?(relative)
    File.mtime(File.join(@dir, "out", relative)) == Time.at(0)
  end

  it "rebuilds a self-including page on later incremental builds when its include changes" do
    write("self.crv", "---\nrender_with_liquid: false\n---\n\n{{ self.crv }}\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
    write("_includes/frag.crv", "fragment edited\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    expect(output("self.html")).to include("fragment edited", "{{ self.crv }}")
  end

  it "survives incremental builds over a mutual include cycle and rebuilds both sides" do
    write("a.crv", "---\nrender_with_liquid: false\n---\n\nalpha\n\n{{ b.crv }}\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta\n\n{{ a.crv }}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
    write("a.crv", "---\nrender_with_liquid: false\n---\n\nalpha edited\n\n{{ b.crv }}\n")
    touch_later("a.crv")
    build({}, incremental: true)
    expect(output("a.html")).to include("alpha edited", "beta")
    expect(output("b.html")).to include("alpha edited", "beta")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta edited\n\n{{ a.crv }}\n")
    touch_later("b.crv")
    build({}, incremental: true)
    expect(output("a.html")).to include("beta edited")
    expect(output("b.html")).to include("beta edited")
  end

  it "survives a cycle that a Liquid include_relative closes" do
    write("lq.crv", "---\n---\n\nliquid side\n\n{% include_relative cv.crv %}\n")
    write("cv.crv", "---\nrender_with_liquid: false\n---\n\ncarve side\n\n{{ lq.crv }}\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
    write("cv.crv", "---\nrender_with_liquid: false\n---\n\ncarve edited\n\n{{ lq.crv }}\n")
    touch_later("cv.crv")
    build({}, incremental: true)
    expect(output("lq.html")).to include("carve edited")
  end

  it "skips a page again once an edit removed its include cycle" do
    write("a.crv", "---\nrender_with_liquid: false\n---\n\nalpha\n\n{{ b.crv }}\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta\n\n{{ a.crv }}\n")
    build({}, incremental: true)
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta alone\n")
    touch_later("b.crv")
    build({}, incremental: true)
    expect(output("a.html")).to include("beta alone")
    age_output("a.html")
    age_output("b.html")
    build({}, incremental: true)
    expect(output_aged?("a.html")).to be(true)
    expect(output_aged?("b.html")).to be(true)
  end

  it "rebuilds a page once after its include is deleted, then skips it" do
    write("pg.crv", "---\nrender_with_liquid: false\n---\n\npage\n\n{{ inc.crv }}\n")
    write("inc.crv", "---\nrender_with_liquid: false\n---\n\ninc body\n")
    build({}, incremental: true)
    expect(output("pg.html")).to include("inc body")
    File.delete(File.join(@dir, "src", "inc.crv"))
    age_output("pg.html")
    build({}, incremental: true)
    expect(output_aged?("pg.html")).to be(false)
    expect(output("pg.html")).to include("{{ inc.crv }}")
    age_output("pg.html")
    build({}, incremental: true)
    expect(output_aged?("pg.html")).to be(true)
    write("inc.crv", "---\nrender_with_liquid: false\n---\n\ninc back\n")
    build({}, incremental: true)
    expect(output("pg.html")).to include("inc back")
    age_output("pg.html")
    build({}, incremental: true)
    expect(output_aged?("pg.html")).to be(true)
  end

  it "drops a transitive include edge once an edit removed it and the file is gone" do
    write("a.crv", "---\nrender_with_liquid: false\n---\n\nalpha\n\n{{ b.crv }}\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta\n\n{{ c.crv }}\n")
    write("c.crv", "---\nrender_with_liquid: false\n---\n\ngamma\n")
    build({}, incremental: true)
    expect(output("a.html")).to include("gamma")
    write("b.crv", "---\nrender_with_liquid: false\n---\n\nbeta alone\n")
    touch_later("b.crv")
    File.delete(File.join(@dir, "src", "c.crv"))
    build({}, incremental: true)
    expect(output("a.html")).to include("beta alone")
    expect(output("a.html")).not_to include("gamma")
    age_output("a.html")
    build({}, incremental: true)
    expect(output_aged?("a.html")).to be(true)
  end

  it "rebuilds a page once a missing include of a nested child appears" do
    write("top.crv", "---\nrender_with_liquid: false\n---\n\n{{ deep/kid.crv }}\n")
    write("deep/kid.crv", "kid\n\n{{ leaf.crv }}\n")
    build({}, incremental: true)
    age_output("top.html")
    build({}, incremental: true)
    expect(output_aged?("top.html")).to be(true)
    write("deep/leaf.crv", "leaf arrived\n")
    build({}, incremental: true)
    expect(output("top.html")).to include("leaf arrived")
  end

  it "keeps a Liquid include edge when the Carve edges are replaced" do
    write("_includes/note.html", "liquid note\n")
    write("mix.crv", "---\n---\n\n{% include note.html %}\n\n{% raw %}{{ _includes/frag.crv }}{% endraw %}\n")
    build({}, incremental: true)
    expect(output("mix.html")).to include("liquid note", "fragment body")
    write("_includes/frag.crv", "fragment edited\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    expect(output("mix.html")).to include("fragment edited")
    write("_includes/note.html", "liquid edited\n")
    touch_later("_includes/note.html")
    build({}, incremental: true)
    expect(output("mix.html")).to include("liquid edited")
  end

  it "rebuilds a page once after an excluded fragment is deleted and re-created" do
    write("uses.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    File.delete(File.join(@dir, "src", "_includes", "frag.crv"))
    build({}, incremental: true)
    write("_includes/frag.crv", "fragment again\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    expect(output("uses.html")).to include("fragment again")
    age_output("uses.html")
    build({}, incremental: true)
    expect(output_aged?("uses.html")).to be(true)
  end

  it "rebuilds an includer when a part from an unwritten collection changes" do
    config_parts = { "parts" => { "output" => false } }
    write("_parts/part.crv", "---\nrender_with_liquid: false\n---\n\npart body\n")
    write("usespart.crv", "---\nrender_with_liquid: false\n---\n\n{{ _parts/part.crv }}\n")
    build_with(config_parts)
    write("_parts/part.crv", "---\nrender_with_liquid: false\n---\n\npart edited\n")
    touch_later("_parts/part.crv")
    build_with(config_parts)
    expect(output("usespart.html")).to include("part edited")
    build_with(config_parts)
    expect(output("usespart.html")).to include("part edited")
  end

  it "rebuilds a page once a non-text include is repaired" do
    write("fixme.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    File.binwrite(File.join(@dir, "src", "_includes", "frag.crv"), "bad \xFF\xFE bytes\n".b)
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    expect(output("fixme.html")).to include("{{ _includes/frag.crv }}")
    age_output("fixme.html")
    build({}, incremental: true)
    expect(output_aged?("fixme.html")).to be(true)
    write("_includes/frag.crv", "fragment repaired\n")
    touch_later("_includes/frag.crv")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    expect(output("fixme.html")).to include("fragment repaired")
  end

  it "takes over include edges persisted before ownership tracking" do
    write("old.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value do |entry|
      entry.delete("carve_targets")
      entry.delete("carve_watch")
    end
    File.binwrite(metadata_file, Marshal.dump(metadata))
    File.delete(File.join(@dir, "src", "_includes", "frag.crv"))
    build({}, incremental: true)
    age_output("old.html")
    build({}, incremental: true)
    expect(output_aged?("old.html")).to be(true)
  end

  it "rebuilds a page once an unreadable include is made readable" do
    write("perm.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    fragment = File.join(@dir, "src", "_includes", "frag.crv")
    File.chmod(0o000, fragment)
    skip "running with permission overrides" if File.readable?(fragment)
    build({}, incremental: true)
    expect(output("perm.html")).to include("{{ _includes/frag.crv }}")
    File.chmod(0o644, fragment)
    build({}, incremental: true)
    expect(output("perm.html")).to include("fragment body")
  end

  it "settles after a change behind a symlink that leads outside the root" do
    outside = File.join(@dir, "elsewhere")
    FileUtils.mkdir_p(outside)
    File.symlink(outside, File.join(@dir, "src", "link"))
    write("linked.crv", "---\nrender_with_liquid: false\n---\n\n{{ link/gone.crv }}\n")
    build({}, incremental: true)
    File.write(File.join(outside, "gone.crv"), "outside\n")
    build({}, incremental: true)
    expect(output("linked.html")).to include("{{ link/gone.crv }}")
    age_output("linked.html")
    build({}, incremental: true)
    expect(output_aged?("linked.html")).to be(true)
  end

  it "keeps a dependency another pre_render hook registered on the first build" do
    write("_data/info.yml", "name: one\n")
    write("dataful.crv", "---\nrender_with_liquid: false\n---\n\ndata page\n")
    data_file = File.join(@dir, "src", "_data", "info.yml")
    hook = proc do |document|
      next unless document.relative_path == "dataful.crv"

      document.site.regenerator.add_dependency(document.site.in_source_dir("dataful.crv"), data_file)
    end
    Jekyll::Hooks.register :pages, :pre_render, priority: :high, &hook
    begin
      build({}, incremental: true)
      age_output("dataful.html")
      write("_data/info.yml", "name: two\n")
      touch_later("_data/info.yml")
      build({}, incremental: true)
      expect(output_aged?("dataful.html")).to be(false)
    ensure
      Jekyll::Hooks.instance_variable_get(:@registry)[:pages][:pre_render].delete(hook)
    end
  end

  it "keeps a hook dependency when the page and its include change together" do
    write("_data/info.yml", "name: one\n")
    write("both.crv", "---\nrender_with_liquid: false\n---\n\nboth\n\n{{ _includes/frag.crv }}\n")
    data_file = File.join(@dir, "src", "_data", "info.yml")
    hook = proc do |document|
      next unless document.relative_path == "both.crv"

      document.site.regenerator.add_dependency(document.site.in_source_dir("both.crv"), data_file)
    end
    Jekyll::Hooks.register :pages, :pre_render, priority: :high, &hook
    begin
      build({}, incremental: true)
      write("both.crv", "---\nrender_with_liquid: false\n---\n\nboth edited\n\n{{ _includes/frag.crv }}\n")
      write("_includes/frag.crv", "fragment edited\n")
      touch_later("both.crv")
      touch_later("_includes/frag.crv")
      build({}, incremental: true)
      age_output("both.html")
      write("_data/info.yml", "name: two\n")
      touch_later("_data/info.yml")
      build({}, incremental: true)
      expect(output_aged?("both.html")).to be(false)
    ensure
      Jekyll::Hooks.instance_variable_get(:@registry)[:pages][:pre_render].delete(hook)
    end
  end

  it "retires a legacy transitive edge that is no longer read once its file is deleted" do
    write("lp.crv", "---\nrender_with_liquid: false\n---\n\n{{ lc.crv }}\n")
    write("lc.crv", "---\nrender_with_liquid: false\n---\n\nchild\n\n{{ ll.crv }}\n")
    write("ll.crv", "---\nrender_with_liquid: false\n---\n\nleaf\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value { |entry| %w[carve_targets carve_watch].each { |field| entry.delete(field) } }
    File.binwrite(metadata_file, Marshal.dump(metadata))
    write("lc.crv", "---\nrender_with_liquid: false\n---\n\nchild alone\n")
    touch_later("lc.crv")
    build({}, incremental: true)
    File.delete(File.join(@dir, "src", "ll.crv"))
    build({}, incremental: true)
    age_output("lp.html")
    build({}, incremental: true)
    expect(output_aged?("lp.html")).to be(true)
  end

  it "settles after a target appears behind a dangling symlink that leaves the root" do
    File.symlink(File.join(@dir, "nowhere"), File.join(@dir, "src", "_dangling"))
    write("dang.crv", "---\nrender_with_liquid: false\n---\n\n{{ _dangling/x.crv }}\n")
    build({}, incremental: true)
    FileUtils.mkdir_p(File.join(@dir, "nowhere"))
    File.write(File.join(@dir, "nowhere", "x.crv"), "outside\n")
    build({}, incremental: true)
    expect(output("dang.html")).to include("{{ _dangling/x.crv }}")
    age_output("dang.html")
    build({}, incremental: true)
    expect(output_aged?("dang.html")).to be(true)
  end

  it "keeps a posts hook dependency when the post and its include change together" do
    write("_data/info.yml", "name: one\n")
    data_file = File.join(@dir, "src", "_data", "info.yml")
    hook = proc { |document| document.site.regenerator.add_dependency(document.path, data_file) }
    Jekyll::Hooks.register :posts, :pre_render, &hook
    begin
      build({}, incremental: true)
      write("_posts/2026-01-01-post.crv", "---\nrender_with_liquid: false\n---\n\nedited\n\n{{ ../_includes/frag.crv }}\n")
      write("_includes/frag.crv", "fragment edited\n")
      touch_later("_posts/2026-01-01-post.crv")
      touch_later("_includes/frag.crv")
      build({}, incremental: true)
      age_output("2026/01/01/post.html")
      write("_data/info.yml", "name: two\n")
      touch_later("_data/info.yml")
      build({}, incremental: true)
      expect(output_aged?("2026/01/01/post.html")).to be(false)
    ensure
      Jekyll::Hooks.instance_variable_get(:@registry)[:posts][:pre_render].delete(hook)
    end
  end

  it "watches a dangling symlink whose target stays inside the root" do
    write("_store/real.crv", "real body\n")
    File.symlink(File.join(@dir, "src", "_store", "real.crv"), File.join(@dir, "src", "_includes", "alias.crv"))
    write("aliased.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/alias.crv }}\n")
    build({}, incremental: true)
    File.delete(File.join(@dir, "src", "_store", "real.crv"))
    build({}, incremental: true)
    expect(output("aliased.html")).to include("{{ _includes/alias.crv }}")
    write("_store/real.crv", "real again\n")
    build({}, incremental: true)
    expect(output("aliased.html")).to include("real again")
  end

  it "rebuilds a page once a symlink that left the root is repaired" do
    outside = File.join(@dir, "far.crv")
    File.write(outside, "far body\n")
    write("rep.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    fragment = File.join(@dir, "src", "_includes", "frag.crv")
    File.delete(fragment)
    File.symlink(outside, fragment)
    build({}, incremental: true)
    expect(output("rep.html")).to include("{{ _includes/frag.crv }}")
    File.delete(fragment)
    write("_includes/frag.crv", "fragment local\n")
    build({}, incremental: true)
    expect(output("rep.html")).to include("fragment local")
  end

  it "rebuilds a page whose layout comes back after a legacy migration" do
    write("_layouts/plain.html", "<main>{{ content }}</main>\n")
    write("laid.crv", "---\nlayout: plain\n---\n\nlaid out\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value { |entry| %w[carve_targets carve_watch].each { |field| entry.delete(field) } }
    File.binwrite(metadata_file, Marshal.dump(metadata))
    layout = File.join(@dir, "src", "_layouts", "plain.html")
    File.delete(layout)
    build({}, incremental: true)
    build({}, incremental: true)
    write("_layouts/plain.html", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("laid.html")).to include("class=\"back\"")
  end

  it "keeps every variant's edges when generated pages share one source" do
    write("_includes/one.crv", "first fragment\n")
    write("_includes/two.crv", "second fragment\n")
    write("variant.crv", "---\n---\n\n{{ \"{{\" }} _includes/{{ page.part }}.crv }}\n")
    generator = Class.new(Jekyll::Generator) do
      def generate(site)
        original = site.pages.find { |page| page.name == "variant.crv" }
        site.pages.delete(original)
        %w[one two].each do |part|
          page = Jekyll::Page.new(site, site.source, "", "variant.crv")
          page.data["part"] = part
          page.data["permalink"] = "/#{part}.html"
          site.pages << page
        end
      end
    end
    begin
      build({}, incremental: true)
      expect(output("one.html")).to include("first fragment")
      expect(output("two.html")).to include("second fragment")
      File.delete(File.join(@dir, "out", "two.html"))
      build({}, incremental: true)
      write("_includes/one.crv", "first edited\n")
      touch_later("_includes/one.crv")
      build({}, incremental: true)
      expect(output("one.html")).to include("first edited")
    ensure
      Jekyll::Generator.instance_variable_get(:@children).delete(generator)
    end
  end

  it "keeps a layout watch when a watched include appears first" do
    write("_layouts/plain.html", "<main>{{ content }}</main>\n")
    write("twowatch.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\n{{ _includes/later.crv }}\n")
    build({}, incremental: true)
    File.delete(File.join(@dir, "src", "_layouts", "plain.html"))
    build({}, incremental: true)
    write("_includes/later.crv", "later body\n")
    build({}, incremental: true)
    expect(output("twowatch.html")).to include("later body")
    write("_layouts/plain.html", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("twowatch.html")).to include("class=\"back\"", "later body")
  end

  it "still forces a full rebuild after Regenerator#clear" do
    write("cleared.crv", "---\nrender_with_liquid: false\n---\n\ncleared\n")
    build({}, incremental: true)
    config = Jekyll.configuration(
      "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
      "quiet" => true, "carve" => { "includes" => true }
    )
    site = Jekyll::Site.new(config)
    site.regenerator.clear
    expect(site.regenerator.metadata).to be_empty
    age_output("cleared.html")
    site.process
    expect(output_aged?("cleared.html")).to be(false)
  end

  it "rebuilds a page whose layout comes back after it was deleted along with a page edit" do
    write("_layouts/plain.html", "<main>{{ content }}</main>\n")
    write("edited.crv", "---\nlayout: plain\n---\n\nfirst\n")
    build({}, incremental: true)
    write("edited.crv", "---\nlayout: plain\n---\n\nsecond\n")
    touch_later("edited.crv")
    File.delete(File.join(@dir, "src", "_layouts", "plain.html"))
    build({}, incremental: true)
    write("_layouts/plain.html", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("edited.html")).to include("class=\"back\"", "second")
  end

  it "settles a watch on a child that is no longer rendered" do
    write("pg2.crv", "---\nrender_with_liquid: false\n---\n\n{{ kid2.crv }}\n")
    write("kid2.crv", "---\nrender_with_liquid: false\n---\n\nkid\n\n{{ leaf2.crv }}\n")
    build({}, incremental: true)
    config = lambda do
      Jekyll.configuration(
        "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
        "quiet" => true, "exclude" => ["kid2.crv"], "carve" => { "includes" => true }
      )
    end
    Jekyll::Site.new(config.call).process
    write("leaf2.crv", "leaf\n")
    Jekyll::Site.new(config.call).process
    Jekyll::Site.new(config.call).process
    age_output("pg2.html")
    Jekyll::Site.new(config.call).process
    expect(output_aged?("pg2.html")).to be(true)
  end

  it "retires an unresolved include watch once the page drops the directive" do
    write("dropper.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/never.crv }}\n")
    build({}, incremental: true)
    write("dropper.crv", "---\nrender_with_liquid: false\n---\n\nno include\n")
    touch_later("dropper.crv")
    build({}, incremental: true)
    write("_includes/never.crv", "now here\n")
    age_output("dropper.html")
    build({}, incremental: true)
    expect(output_aged?("dropper.html")).to be(true)
  end

  it "settles a deleted non-Carve fragment in metadata written before target tracking" do
    write("_includes/plain.txt", "plain text\n")
    write("txtpage.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/plain.txt }}\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value { |entry| %w[carve_targets carve_watch].each { |field| entry.delete(field) } }
    File.binwrite(metadata_file, Marshal.dump(metadata))
    File.delete(File.join(@dir, "src", "_includes", "plain.txt"))
    build({}, incremental: true)
    age_output("txtpage.html")
    build({}, incremental: true)
    expect(output_aged?("txtpage.html")).to be(true)
  end

  it "keeps a deleted .crv layout edge when the page is edited in the same build" do
    write("_layouts/plain.crv", "<main>{{ content }}</main>\n")
    write("crvlaid.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    write("crvlaid.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\nedited {{ _includes/frag.crv }}\n")
    touch_later("crvlaid.crv")
    File.delete(File.join(@dir, "src", "_layouts", "plain.crv"))
    build({}, incremental: true)
    write("_layouts/plain.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("crvlaid.html")).to match(/class="back".*edited/m)
  end

  it "keeps a deleted .crv layout edge from older metadata across a page edit" do
    write("_layouts/plain.crv", "<main>{{ content }}</main>\n")
    write("oldlaid.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\nfirst\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value { |entry| %w[carve_targets carve_watch].each { |field| entry.delete(field) } }
    File.binwrite(metadata_file, Marshal.dump(metadata))
    write("oldlaid.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\nsecond\n")
    touch_later("oldlaid.crv")
    File.delete(File.join(@dir, "src", "_layouts", "plain.crv"))
    build({}, incremental: true)
    write("_layouts/plain.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("oldlaid.html")).to match(/class="back".*second/m)
  end

  it "does not watch an include that an edit dropped in the build that deleted it" do
    write("dropdel.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/frag.crv }}\n")
    build({}, incremental: true)
    write("dropdel.crv", "---\nrender_with_liquid: false\n---\n\nplain now\n")
    touch_later("dropdel.crv")
    File.delete(File.join(@dir, "src", "_includes", "frag.crv"))
    build({}, incremental: true)
    write("_includes/frag.crv", "fragment back\n")
    age_output("dropdel.html")
    build({}, incremental: true)
    expect(output_aged?("dropdel.html")).to be(true)
  end

  it "stops watching a missing include once a nested edit dropped its directive" do
    write("nested.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/b.crv }}\n")
    write("_includes/b.crv", "bee\n\n{{ leaf.crv }}\n")
    build({}, incremental: true)
    write("_includes/b.crv", "bee alone\n")
    touch_later("_includes/b.crv")
    age_output("nested.html")
    build({}, incremental: true)
    expect(output_aged?("nested.html")).to be(false)
    expect(output("nested.html")).to include("bee alone")
    write("_includes/leaf.crv", "leaf arrived\n")
    age_output("nested.html")
    build({}, incremental: true)
    expect(output_aged?("nested.html")).to be(true)
    write("_includes/leaf.crv", "leaf edited\n")
    touch_later("_includes/leaf.crv")
    build({}, incremental: true)
    expect(output_aged?("nested.html")).to be(true)
  end

  it "keeps a watch on a .crv layout a nested edit dropped as an include in the build that deleted it" do
    write("_layouts/plain.crv", "<main>{{ content }}</main>\n")
    write("_includes/b.crv", "bee\n\n{{ ../_layouts/plain.crv }}\n")
    write("both.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\n{{ _includes/b.crv }}\n")
    build({}, incremental: true)
    write("_includes/b.crv", "bee alone\n")
    touch_later("_includes/b.crv")
    File.delete(File.join(@dir, "src", "_layouts", "plain.crv"))
    build({}, incremental: true)
    write("_layouts/plain.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("both.html")).to match(/class="back".*bee alone/m)
  end

  it "keeps a watch on a deleted .crv layout once a later nested edit drops it as an include" do
    write("_layouts/plain.crv", "<main>{{ content }}</main>\n")
    write("_includes/b.crv", "bee\n\n{{ ../_layouts/plain.crv }}\n")
    write("later.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\n{{ _includes/b.crv }}\n")
    build({}, incremental: true)
    File.delete(File.join(@dir, "src", "_layouts", "plain.crv"))
    build({}, incremental: true)
    write("_includes/b.crv", "bee alone\n")
    touch_later("_includes/b.crv")
    build({}, incremental: true)
    write("_layouts/plain.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("later.html")).to match(/class="back".*bee alone/m)
  end

  it "keeps a symlink watch that moved between pages generated from one source" do
    File.symlink(File.join(@dir, "src", "_store", "first.crv"), File.join(@dir, "src", "_includes", "link.crv"))
    write("_includes/one.crv", "one\n\n{{ link.crv }}\n")
    write("_includes/two.crv", "two\n")
    write("moved.crv", "---\n---\n\n{{ \"{{\" }} _includes/{{ page.part }}.crv }}\n")
    generator = Class.new(Jekyll::Generator) do
      def generate(site)
        original = site.pages.find { |page| page.name == "moved.crv" }
        site.pages.delete(original)
        %w[one two].each do |part|
          page = Jekyll::Page.new(site, site.source, "", "moved.crv")
          page.data["part"] = part
          page.data["permalink"] = "/#{part}.html"
          site.pages << page
        end
      end
    end
    begin
      build({}, incremental: true)
      write("_store/first.crv", "first body\n")
      write("_includes/one.crv", "one\n")
      write("_includes/two.crv", "two\n\n{{ link.crv }}\n")
      touch_later("_includes/one.crv")
      touch_later("_includes/two.crv")
      build({}, incremental: true)
      expect(output("two.html")).to include("first body")
      write("_store/second.crv", "second body\n")
      link = File.join(@dir, "src", "_includes", "link.crv")
      File.delete(link)
      File.symlink(File.join(@dir, "src", "_store", "second.crv"), link)
      build({}, incremental: true)
      expect(output("two.html")).to include("second body")
    ensure
      Jekyll::Generator.instance_variable_get(:@children).delete(generator)
    end
  end

  it "keeps a watch on a layout a nested fragment names in the build that deletes it" do
    write("_layouts/shared.crv", "<main>{{ content }}</main>\n")
    write("_includes/c.crv", "sea\n")
    write("named.crv", "---\nlayout: shared\nrender_with_liquid: false\n---\n\n{{ _includes/c.crv }}\n")
    build({}, incremental: true)
    write("_includes/c.crv", "sea\n\n{{ ../_layouts/shared.crv }}\n")
    touch_later("_includes/c.crv")
    File.delete(File.join(@dir, "src", "_layouts", "shared.crv"))
    build({}, incremental: true)
    write("_includes/c.crv", "sea alone\n")
    touch_later("_includes/c.crv")
    build({}, incremental: true)
    write("_layouts/shared.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("named.html")).to match(/class="back".*sea alone/m)
  end

  def with_variants(source, parts)
    generator = Class.new(Jekyll::Generator) do
      define_method(:generate) do |site|
        original = site.pages.find { |page| page.name == source }
        site.pages.delete(original)
        parts.each do |name, part|
          page = Jekyll::Page.new(site, site.source, "", source)
          page.data["part"] = part
          page.data["permalink"] = "/#{name}.html"
          site.pages << page
        end
      end
    end
    yield
  ensure
    Jekyll::Generator.instance_variable_get(:@children).delete(generator)
  end

  it "keeps a symlink watch a skipped page still reads" do
    write("_store/first.crv", "first body\n")
    link = File.join(@dir, "src", "_includes", "link.crv")
    File.symlink(File.join(@dir, "src", "_store", "first.crv"), link)
    write("_includes/viaone.crv", "one\n\n{{ link.crv }}\n")
    write("_includes/plain.crv", "plain\n")
    write("skip.crv", "---\n---\n\n{{ \"{{\" }} _includes/{{ page.part }}.crv }}\n")
    parts = { "s1" => "viaone", "s2" => "viaone" }
    with_variants("skip.crv", parts) do
      build({}, incremental: true)
      expect(output("s1.html")).to include("first body")
      File.delete(link)
      File.delete(File.join(@dir, "out", "s2.html"))
      build({}, incremental: true)
      parts["s2"] = "plain"
      File.delete(File.join(@dir, "out", "s2.html"))
      build({}, incremental: true)
      write("_store/second.crv", "second body\n")
      File.symlink(File.join(@dir, "src", "_store", "second.crv"), link)
      build({}, incremental: true)
      expect(output("s1.html")).to include("second body")
    end
  end

  it "keeps the watches of a generated page whose URL changed, as its output may come back" do
    write("_includes/withleaf.crv", "bee\n\n{{ moved-leaf.crv }}\n")
    write("renamed.crv", "---\n---\n\n{{ \"{{\" }} _includes/{{ page.part }}.crv }}\n")
    parts = { "old" => "withleaf" }
    with_variants("renamed.crv", parts) do
      build({}, incremental: true)
      parts.delete("old")
      parts["new"] = "withleaf"
      write("_includes/withleaf.crv", "bee alone\n")
      touch_later("_includes/withleaf.crv")
      build({}, incremental: true)
      expect(output("new.html")).to include("bee alone")
      metadata = Marshal.load(File.binread(File.join(@dir, "src", ".jekyll-metadata")))
      entry = metadata[File.join(@dir, "src", "renamed.crv")]
      expect(entry["carve_watch"]).to have_key(File.join(@dir, "src", "_includes", "moved-leaf.crv"))
    end
  end

  it "watches a symlink include a nested fragment names again after dropping it" do
    link = File.join(@dir, "src", "_includes", "relink.crv")
    File.symlink(File.join(@dir, "src", "_store", "first.crv"), link)
    write("_includes/holder.crv", "holder\n\n{{ relink.crv }}\n")
    write("relinked.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/holder.crv }}\n")
    build({}, incremental: true)
    write("_includes/holder.crv", "holder alone\n")
    touch_later("_includes/holder.crv")
    build({}, incremental: true)
    write("_store/first.crv", "first body\n")
    write("_includes/holder.crv", "holder\n\n{{ relink.crv }}\n")
    File.utime(File.mtime(link) + 20, File.mtime(link) + 20, File.join(@dir, "src", "_includes", "holder.crv"))
    build({}, incremental: true)
    expect(output("relinked.html")).to include("first body")
    write("_store/second.crv", "second body\n")
    File.delete(link)
    File.symlink(File.join(@dir, "src", "_store", "second.crv"), link)
    build({}, incremental: true)
    expect(output("relinked.html")).to include("second body")
  end

  it "keeps a watch on a layout missing from the start once a nested fragment drops it" do
    write("_includes/d.crv", "dee\n\n{{ ../_layouts/absent.crv }}\n")
    write("absent.crv", "---\nlayout: absent\nrender_with_liquid: false\n---\n\n{{ _includes/d.crv }}\n")
    build({}, incremental: true)
    write("_includes/d.crv", "dee alone\n")
    touch_later("_includes/d.crv")
    build({}, incremental: true)
    write("_layouts/absent.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("absent.html")).to match(/class="back".*dee alone/m)
  end

  it "keeps a watch when a skipped page's permalink names the same output" do
    write("_includes/e.crv", "eee\n\n{{ spelled.crv }}\n")
    write("spelled.crv", "---\n---\n\n{{ \"{{\" }} _includes/e.crv }}\n")
    permalinks = ["/demo/"]
    generator = Class.new(Jekyll::Generator) do
      define_method(:generate) do |site|
        site.pages.find { |page| page.name == "spelled.crv" }.data["permalink"] = permalinks.first
      end
    end
    begin
      build({}, incremental: true)
      permalinks[0] = "/demo/index.html"
      build({}, incremental: true)
      write("_includes/spelled.crv", "spelled out\n")
      build({}, incremental: true)
      expect(output("demo/index.html")).to include("spelled out")
    ensure
      Jekyll::Generator.instance_variable_get(:@children).delete(generator)
    end
  end

  it "retires a dropped include watch on a file outside the layouts directory named like a requested layout" do
    write("_layouts/default.html", "<main>{{ content }}</main>\n")
    write("_store/one.crv", "one body\n")
    write("_store/two.crv", "two body\n")
    link = File.join(@dir, "src", "_includes", "default.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), link)
    write("_includes/frag.crv", "frag\n\n{{ default.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    expect(output("notes/pg.html")).to include("one body")
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    page = File.join(@dir, "out", "notes", "pg.html")
    expect(File.read(page)).to include("frag alone")
    aged = File.mtime(page) - 60
    File.utime(aged, aged, page)
    File.delete(link)
    File.symlink(File.join(@dir, "src", "_store", "two.crv"), link)
    build({}, incremental: true)
    expect(File.mtime(page)).to eq(aged)
  end

  it "counts a theme layouts directory that does not exist yet as a layout directory" do
    theme = File.join(@dir, "theme")
    FileUtils.mkdir_p(theme)
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    allow(site).to receive(:theme).and_return(instance_double(Jekyll::Theme, root: theme))
    dirs = Jekyll::Carve::IncludeEdges.layout_dirs(site)
    layout = File.join(theme, "_layouts", "default.crv")
    expect(Jekyll::Carve::IncludeEdges.layout_file?(layout, ["default"], dirs)).to be(true)
    expect(Jekyll::Carve::IncludeEdges.layout_file?(File.join(theme, "default.crv"), ["default"], dirs)).to be(false)
  end

  it "does not count a theme layouts symlink Jekyll refused as a layout directory" do
    theme = File.join(@dir, "theme")
    FileUtils.mkdir_p(File.join(@dir, "elsewhere"))
    FileUtils.mkdir_p(theme)
    File.symlink(File.join(@dir, "elsewhere"), File.join(theme, "_layouts"))
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    allow(site).to receive(:theme).and_return(instance_double(Jekyll::Theme, root: theme))
    dirs = Jekyll::Carve::IncludeEdges.layout_dirs(site)
    outside = File.join(@dir, "elsewhere", "default.crv")
    expect(Jekyll::Carve::IncludeEdges.layout_file?(outside, ["default"], dirs)).to be(false)
  end

  it "counts a dangling theme layouts symlink inside the theme as a layout directory" do
    theme = File.join(@dir, "theme")
    FileUtils.mkdir_p(theme)
    File.symlink(File.join(theme, "later"), File.join(theme, "_layouts"))
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    allow(site).to receive(:theme).and_return(instance_double(Jekyll::Theme, root: theme))
    dirs = Jekyll::Carve::IncludeEdges.layout_dirs(site)
    expect(Jekyll::Carve::IncludeEdges.layout_file?(File.join(theme, "later", "default.crv"), ["default"], dirs)).to be(true)
  end

  it "checks a skipped output's layout against the layouts directory of its own build" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_a"))
    File.symlink(File.join(@dir, "src", "_a", "default.crv"), File.join(@dir, "src", "_includes", "lay-a.crv"))
    write("_includes/q.crv", "queue\n\n{{ lay-a.crv }}\n")
    write("twodest.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ _includes/q.crv }}\n")
    build_in = lambda do |side|
      config = Jekyll.configuration(
        "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out-#{side}"),
        "layouts_dir" => "_#{side}", "quiet" => true, "carve" => { "includes" => true }
      )
      Jekyll::Site.new(config).process
    end
    build_in.call("a")
    build_in.call("b")
    write("_includes/q.crv", "queue alone\n")
    touch_later("_includes/q.crv")
    build_in.call("a")
    touch_later("_includes/q.crv")
    build_in.call("b")
    write("_a/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    build_in.call("a")
    expect(File.read(File.join(@dir, "out-a", "twodest.html"))).to match(/class="back".*queue alone/m)
  end

  it "counts a layout reached at an intermediate symlink hop but no file without an extension" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts", "default.d"))
    write("_store/one.crv", "one\n")
    layout = File.join(@dir, "src", "_layouts", "default.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), layout)
    hop = File.join(@dir, "src", "_includes", "hop.crv")
    File.symlink(layout, hop)
    relative = File.join(@dir, "src", "_includes", "relhop.crv")
    File.symlink("../_layouts/default.crv", relative)
    File.delete(layout)
    File.symlink("../_store/one.crv", layout)
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    dirs = Jekyll::Carve::IncludeEdges.layout_dirs(site)
    expect(Jekyll::Carve::IncludeEdges.layout_file?(hop, ["default"], dirs)).to be(true)
    expect(Jekyll::Carve::IncludeEdges.layout_file?(relative, ["default"], dirs)).to be(true)
    plain = File.join(@dir, "src", "_layouts", "default.d", "item")
    expect(Jekyll::Carve::IncludeEdges.layout_file?(plain, ["default"], dirs)).to be(false)
  end

  it "treats a dropped include symlink to a layout path that is not valid UTF-8 as no layout" do
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    dirs = Jekyll::Carve::IncludeEdges.layout_dirs(site)
    link = File.join(@dir, "src", "_includes", "bad.crv")
    File.symlink("../_layouts/bad-\xFF.crv".b, link)
    expect(Jekyll::Carve::IncludeEdges.layout_file?(link, ["bad"], dirs)).to be(false)
  end

  it "matches a layout by name for an output whose layout directories were never recorded" do
    path = File.join(@dir, "src", "_a", "default.crv")
    expect(Jekyll::Carve::IncludeEdges.layout_hop?([path], ["default"], nil)).to be(true)
    expect(Jekyll::Carve::IncludeEdges.layout_hop?([path], ["other"], nil)).to be(false)
  end

  it "keeps a dropped include watch that a requested layout links through" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    alias_path = File.join(@dir, "src", "_includes", "default.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), alias_path)
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(alias_path, File.join(@dir, "src", "_layouts", "default.crv"))
    write("_includes/frag.crv", "frag\n\n{{ default.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    same = File.mtime(File.join(@dir, "src", "_store", "one.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    File.delete(alias_path)
    File.symlink(File.join(@dir, "src", "_store", "two.crv"), alias_path)
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "retires a dropped include watch that only shares its target with a layout" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "two\n")
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), File.join(@dir, "src", "_layouts", "default.crv"))
    alias_path = File.join(@dir, "src", "_includes", "x.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), alias_path)
    write("_includes/frag.crv", "frag\n\n{{ x.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    page = File.join(@dir, "out", "notes", "pg.html")
    aged = File.mtime(page) - 60
    File.utime(aged, aged, page)
    File.delete(alias_path)
    File.symlink(File.join(@dir, "src", "_store", "two.crv"), alias_path)
    build({}, incremental: true)
    expect(File.mtime(page)).to eq(aged)
  end

  it "builds when a page whose layout name holds a null byte drops an include" do
    write("_store/one.crv", "one\n")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), File.join(@dir, "src", "_includes", "nul.crv"))
    write("_includes/frag.crv", "frag\n\n{{ nul.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: \"bad\\0name\"\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    expect { build({}, incremental: true) }.not_to raise_error
    expect(output("notes/pg.html")).to include("frag alone")
  end

  it "accepts only layout names Jekyll's layout reader can produce" do
    expect(Jekyll::Carve::IncludeEdges.layout_key?("parts/default")).to be(true)
    expect(Jekyll::Carve::IncludeEdges.layout_key?("../_includes/default")).to be(false)
    expect(Jekyll::Carve::IncludeEdges.layout_key?("/abs")).to be(false)
    expect(Jekyll::Carve::IncludeEdges.layout_key?("")).to be(false)
    expect(Jekyll::Carve::IncludeEdges.layout_key?("default/")).to be(false)
  end

  it "keeps a dropped include watch that shares an intermediate link with a layout" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    active = File.join(@dir, "src", "_store", "active.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), active)
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(active, File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink(active, File.join(@dir, "src", "_includes", "shared.crv"))
    write("_includes/frag.crv", "frag\n\n{{ shared.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    same = File.mtime(File.join(@dir, "src", "_store", "one.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    File.delete(active)
    File.symlink(File.join(@dir, "src", "_store", "two.crv"), active)
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "keeps a dropped include watch that shares a directory link with a layout" do
    write("_store/d1/default.crv", "<main>{{ content }}</main>\n")
    write("_store/d2/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    active = File.join(@dir, "src", "_store", "active")
    File.symlink(File.join(@dir, "src", "_store", "d1"), active)
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(active, "default.crv"), File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink(File.join(active, "default.crv"), File.join(@dir, "src", "_includes", "viadir.crv"))
    write("_includes/frag.crv", "frag\n\n{{ viadir.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    same = File.mtime(File.join(@dir, "src", "_store", "d1", "default.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "d2", "default.crv"))
    File.delete(active)
    File.symlink(File.join(@dir, "src", "_store", "d2"), active)
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  def drop_and_age(include_name)
    write("_includes/frag.crv", "frag\n\n{{ #{include_name} }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    page = File.join(@dir, "out", "notes", "pg.html")
    aged = File.mtime(page) - 60
    File.utime(aged, aged, page)
    aged
  end

  def relink(relative, target)
    path = File.join(@dir, "src", relative)
    File.delete(path)
    File.symlink(target, path)
  end

  it "keeps a dropped include watch sharing a directory link spelled relatively" do
    write("_store/d1/default.crv", "<main>{{ content }}</main>\n")
    write("_store/d2/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    File.symlink(File.join(@dir, "src", "_store", "d1"), File.join(@dir, "src", "_store", "active"))
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(@dir, "src", "_store", "active", "default.crv"), File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink("../_store/active/default.crv", File.join(@dir, "src", "_includes", "rel.crv"))
    drop_and_age("rel.crv")
    same = File.mtime(File.join(@dir, "src", "_store", "d1", "default.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "d2", "default.crv"))
    relink("_store/active", File.join(@dir, "src", "_store", "d2"))
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "re-checks a watch kept for a layout tie and retires it once the tie is gone" do
    write("_store/d1/default.crv", "<main>{{ content }}</main>\n")
    write("_store/d1/other.crv", "other\n")
    write("_y/one.crv", "one\n")
    write("_y/two.crv", "two\n")
    File.symlink(File.join(@dir, "src", "_store", "d1"), File.join(@dir, "src", "_store", "active"))
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(@dir, "src", "_store", "active", "default.crv"), File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink(File.join(@dir, "src", "_store", "active", "other.crv"), File.join(@dir, "src", "_includes", "x.crv"))
    drop_and_age("x.crv")
    rebuilt = %w[one.crv two.crv one.crv].map do |name|
      age_output("notes/pg.html")
      relink("_includes/x.crv", File.join(@dir, "src", "_y", name))
      build({}, incremental: true)
      !output_aged?("notes/pg.html")
    end
    expect(rebuilt).to eq([true, false, false])
    expect(output("notes/pg.html")).to match(/<main>.*frag alone/m)
  end

  it "keeps a re-checked layout tie watch while the tie holds" do
    write("_store/d1/default.crv", "<main>{{ content }}</main>\n")
    write("_store/d2/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    write("_store/d1/other.crv", "other\n")
    File.symlink(File.join(@dir, "src", "_store", "d1"), File.join(@dir, "src", "_store", "active"))
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(@dir, "src", "_store", "active", "default.crv"), File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink(File.join(@dir, "src", "_store", "active", "other.crv"), File.join(@dir, "src", "_includes", "x.crv"))
    drop_and_age("x.crv")
    write("_includes/frag.crv", "frag again\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    same = File.mtime(File.join(@dir, "src", "_store", "d1", "default.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "d2", "default.crv"))
    relink("_store/active", File.join(@dir, "src", "_store", "d2"))
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag again/m)
  end

  it "retires a watch kept for a file link tie once the include leaves the link" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_y/one.crv", "one\n")
    write("_y/two.crv", "two\n")
    active = File.join(@dir, "src", "_store", "active.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), active)
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(active, File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink(active, File.join(@dir, "src", "_includes", "x.crv"))
    drop_and_age("x.crv")
    rebuilt = %w[one.crv two.crv one.crv].map do |name|
      age_output("notes/pg.html")
      relink("_includes/x.crv", File.join(@dir, "src", "_y", name))
      build({}, incremental: true)
      !output_aged?("notes/pg.html")
    end
    expect(rebuilt).to eq([true, false, false])
  end

  it "keeps a dropped include watch on the plain file a layout link reaches" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    alias_path = File.join(@dir, "src", "_includes", "default.crv")
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), alias_path)
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink(alias_path, File.join(@dir, "src", "_layouts", "default.crv"))
    write("_includes/frag.crv", "frag\n\n{{ default.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true)
    File.delete(alias_path)
    File.write(alias_path, "<main>{{ content }}</main>\n")
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true)
    same = File.mtime(alias_path)
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    relink("_includes/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "retires a dropped include watch that reaches a layout's plain file under another spelling" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "two\n")
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    File.symlink("../_store/one.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    File.symlink("../_store/one.crv", File.join(@dir, "src", "_layouts", "x.crv"))
    aged = drop_and_age("../_layouts/x.crv")
    relink("_layouts/x.crv", "../_store/two.crv")
    build({}, incremental: true)
    expect(File.mtime(File.join(@dir, "out", "notes", "pg.html"))).to eq(aged)
  end

  it "retires a dropped layout-named include watch when the site lies under a symlinked directory" do
    FileUtils.mkdir_p(File.join(@dir, "real"))
    File.symlink(File.join(@dir, "real"), File.join(@dir, "linked"))
    @dir = File.join(@dir, "linked")
    write("_layouts/default.html", "<main>{{ content }}</main>\n")
    write("_store/one.crv", "one body\n")
    write("_store/two.crv", "two body\n")
    FileUtils.mkdir_p(File.join(@dir, "src", "_includes"))
    File.symlink(File.join(@dir, "src", "_store", "one.crv"), File.join(@dir, "src", "_includes", "default.crv"))
    aged = drop_and_age("default.crv")
    relink("_includes/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true)
    expect(File.mtime(File.join(@dir, "out", "notes", "pg.html"))).to eq(aged)
  end

  it "keeps a dropped include watch sharing a theme link with a missing layout" do
    write("_themes/plain/layouts/.keep", "")
    write("_themes/plain/includes/default.crv", "plain include\n")
    write("_themes/fancy/layouts/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    write("_themes/fancy/includes/default.crv", "fancy include\n")
    active = File.join(@dir, "src", "_themes", "active")
    File.symlink(File.join(@dir, "src", "_themes", "plain"), active)
    File.symlink(File.join(active, "layouts"), File.join(@dir, "src", "_layouts"))
    File.symlink(File.join(active, "includes", "default.crv"), File.join(@dir, "src", "_includes", "themed.crv"))
    drop_and_age("themed.crv")
    relink("_themes/active", File.join(@dir, "src", "_themes", "fancy"))
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "keeps a watch on a missing layout reached through a symlinked layouts directory" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_shared"))
    File.symlink(File.join(@dir, "src", "_shared"), File.join(@dir, "src", "_layouts"))
    write("_includes/f.crv", "eff\n\n{{ ../_shared/absent2.crv }}\n")
    write("shared.crv", "---\nlayout: absent2\nrender_with_liquid: false\n---\n\n{{ _includes/f.crv }}\n")
    build({}, incremental: true)
    write("_includes/f.crv", "eff alone\n")
    touch_later("_includes/f.crv")
    build({}, incremental: true)
    write("_shared/absent2.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("shared.html")).to match(/class="back".*eff alone/m)
  end

  it "keeps a watch on a missing layout behind a dangling layouts symlink" do
    File.symlink(File.join(@dir, "src", "_later"), File.join(@dir, "src", "_layouts"))
    write("_includes/g.crv", "gee\n\n{{ ../_later/plain3.crv }}\n")
    write("dangling.crv", "---\nlayout: plain3\nrender_with_liquid: false\n---\n\n{{ _includes/g.crv }}\n")
    build({}, incremental: true)
    write("_includes/g.crv", "gee alone\n")
    touch_later("_includes/g.crv")
    build({}, incremental: true)
    write("_later/plain3.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("dangling.html")).to match(/class="back".*gee alone/m)
  end

  it "keeps the watches of skipped pages when the destination is reached through a symlink" do
    write("_includes/h.crv", "aitch\n\n{{ later-h.crv }}\n")
    write("desty.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/h.crv }}\n")
    build({}, incremental: true)
    File.symlink(File.join(@dir, "out"), File.join(@dir, "out-link"))
    config = Jekyll.configuration(
      "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out-link"),
      "quiet" => true, "carve" => { "includes" => true }
    )
    Jekyll::Site.new(config).process
    write("_includes/later-h.crv", "later aitch\n")
    build({}, incremental: true)
    expect(output("desty.html")).to include("later aitch")
  end

  it "builds incrementally beside a static .crv file in a collection" do
    write("_notes/static.crv", "plain text, no front matter\n")
    build({}, incremental: true)
    expect { build({}, incremental: true) }.not_to raise_error
  end

  it "keeps a watch on a missing layout in a layouts subdirectory" do
    write("_includes/k.crv", "kay\n\n{{ ../_layouts/parts/absent4.crv }}\n")
    write("subdir.crv", "---\nlayout: parts/absent4\nrender_with_liquid: false\n---\n\n{{ _includes/k.crv }}\n")
    build({}, incremental: true)
    write("_includes/k.crv", "kay alone\n")
    touch_later("_includes/k.crv")
    build({}, incremental: true)
    write("_layouts/parts/absent4.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("subdir.html")).to match(/class="back".*kay alone/m)
  end

  it "keeps a watch on a missing layout an include symlink names under another name" do
    File.symlink(File.join(@dir, "src", "_layouts", "absent5.crv"), File.join(@dir, "src", "_includes", "lay.crv"))
    write("_includes/m.crv", "em\n\n{{ lay.crv }}\n")
    write("aliaslay.crv", "---\nlayout: absent5\nrender_with_liquid: false\n---\n\n{{ _includes/m.crv }}\n")
    build({}, incremental: true)
    write("_includes/m.crv", "em alone\n")
    touch_later("_includes/m.crv")
    build({}, incremental: true)
    write("_layouts/absent5.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("aliaslay.html")).to match(/class="back".*em alone/m)
  end

  it "keeps a watch on a missing layout reached through a symlinked include directory" do
    File.symlink(File.join(@dir, "src", "_layouts", "parts"), File.join(@dir, "src", "_includes", "theme"))
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts", "parts"))
    write("_includes/n.crv", "en\n\n{{ theme/absent6.crv }}\n")
    write("viadir.crv", "---\nlayout: parts/absent6\nrender_with_liquid: false\n---\n\n{{ _includes/n.crv }}\n")
    build({}, incremental: true)
    write("_includes/n.crv", "en alone\n")
    touch_later("_includes/n.crv")
    build({}, incremental: true)
    write("_layouts/parts/absent6.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("viadir.html")).to match(/class="back".*en alone/m)
  end

  it "builds over a dangling include symlink whose target starts with a tilde" do
    File.symlink("~nobodyhere/file.crv", File.join(@dir, "src", "_includes", "tilde.crv"))
    write("_includes/p.crv", "pee\n\n{{ tilde.crv }}\n")
    write("tilded.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/p.crv }}\n")
    build({}, incremental: true)
    write("_includes/p.crv", "pee alone\n")
    touch_later("_includes/p.crv")
    expect { build({}, incremental: true) }.not_to raise_error
    expect(output("tilded.html")).to include("pee alone")
  end

  it "keeps a layout watch whose symlink target climbs out of another symlink" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts", "parts", "assets"))
    File.symlink(File.join(@dir, "src", "_layouts", "parts", "assets"), File.join(@dir, "src", "_includes", "theme2"))
    File.symlink("theme2/../absent7.crv", File.join(@dir, "src", "_includes", "lay7.crv"))
    write("_includes/q.crv", "queue\n\n{{ lay7.crv }}\n")
    write("climb.crv", "---\nlayout: parts/absent7\nrender_with_liquid: false\n---\n\n{{ _includes/q.crv }}\n")
    build({}, incremental: true)
    write("_includes/q.crv", "queue alone\n")
    touch_later("_includes/q.crv")
    build({}, incremental: true)
    write("_layouts/parts/absent7.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("climb.html")).to match(/class="back".*queue alone/m)
  end

  it "builds over a dangling include symlink whose target is not valid UTF-8" do
    File.symlink("bad-\xFF.crv".b, File.join(@dir, "src", "_includes", "badname.crv"))
    write("_includes/r.crv", "are\n\n{{ badname.crv }}\n")
    write("badlink.crv", "---\nlayout: nolayout\nrender_with_liquid: false\n---\n\n{{ _includes/r.crv }}\n")
    build({}, incremental: true)
    write("_includes/r.crv", "are alone\n")
    touch_later("_includes/r.crv")
    expect { build({}, incremental: true) }.not_to raise_error
  end

  it "keeps the watches of one destination when another one is built" do
    write("twodest.crv", "---\n---\n\ntee\n\n{% if site.with_leaf %}{{ \"{{\" }} _includes/dest-leaf.crv }}{% endif %}\n")
    config = lambda do |dest, with_leaf|
      Jekyll.configuration(
        "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, dest),
        "quiet" => true, "with_leaf" => with_leaf, "carve" => { "includes" => true }
      )
    end
    Jekyll::Site.new(config.call("out", true)).process
    Jekyll::Site.new(config.call("out2", false)).process
    write("_includes/dest-leaf.crv", "dest leaf\n")
    Jekyll::Site.new(config.call("out", true)).process
    expect(output("twodest.html")).to include("dest leaf")
  end

  it "rebuilds a page once a directory symlink moves to hard-linked copies of its include" do
    write("_a/shared.crv", "shared\n\n{{ leaf.crv }}\n")
    write("_a/leaf.crv", "leaf from a\n")
    write("_b/leaf.crv", "leaf from b\n")
    File.link(File.join(@dir, "src", "_a", "shared.crv"), File.join(@dir, "src", "_b", "shared.crv"))
    lib = File.join(@dir, "src", "_includes", "lib")
    File.symlink(File.join(@dir, "src", "_a"), lib)
    write("hardlinked.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/lib/shared.crv }}\n")
    build({}, incremental: true)
    expect(output("hardlinked.html")).to include("leaf from a")
    File.delete(lib)
    File.symlink(File.join(@dir, "src", "_b"), lib)
    build({}, incremental: true)
    expect(output("hardlinked.html")).to include("leaf from b")
  end

  it "keeps watching a repaired symlink include once it resolves" do
    File.symlink(File.join(@dir, "src", "_store", "first.crv"), File.join(@dir, "src", "_includes", "link.crv"))
    write("linked.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/link.crv }}\n")
    build({}, incremental: true)
    write("_store/first.crv", "first body\n")
    build({}, incremental: true)
    expect(output("linked.html")).to include("first body")
    write("_store/second.crv", "second body\n")
    link = File.join(@dir, "src", "_includes", "link.crv")
    File.delete(link)
    File.symlink(File.join(@dir, "src", "_store", "second.crv"), link)
    build({}, incremental: true)
    expect(output("linked.html")).to include("second body")
  end

  it "rebuilds a document of a collection named documents once its missing include appears" do
    write("_documents/doc.crv", "---\nrender_with_liquid: false\n---\n\n{{ ../_includes/late.crv }}\n")
    config = lambda do
      Jekyll.configuration(
        "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
        "quiet" => true, "collections" => { "documents" => { "output" => true } }, "carve" => { "includes" => true }
      )
    end
    Jekyll::Site.new(config.call).process
    write("_includes/late.crv", "late body\n")
    Jekyll::Site.new(config.call).process
    expect(output("documents/doc.html")).to include("late body")
  end

  it "rebuilds a page each time an include it still names comes back" do
    write("returns.crv", "---\nrender_with_liquid: false\n---\n\n{{ _includes/comes.crv }}\n")
    build({}, incremental: true)
    write("_includes/comes.crv", "here once\n")
    build({}, incremental: true)
    expect(output("returns.html")).to include("here once")
    File.delete(File.join(@dir, "src", "_includes", "comes.crv"))
    build({}, incremental: true)
    build({}, incremental: true)
    write("_includes/comes.crv", "here again\n")
    build({}, incremental: true)
    expect(output("returns.html")).to include("here again")
  end

  it "keeps a watch another page from the same source still reports" do
    write("_includes/one.crv", "first fragment\n\n{{ leaf.crv }}\n")
    write("_includes/two.crv", "second fragment\n")
    write("variant.crv", "---\n---\n\n{{ \"{{\" }} _includes/{{ page.part }}.crv }}\n")
    generator = Class.new(Jekyll::Generator) do
      def generate(site)
        original = site.pages.find { |page| page.name == "variant.crv" }
        site.pages.delete(original)
        %w[one two].each do |part|
          page = Jekyll::Page.new(site, site.source, "", "variant.crv")
          page.data["part"] = part
          page.data["permalink"] = "/#{part}.html"
          site.pages << page
        end
      end
    end
    begin
      build({}, incremental: true)
      File.delete(File.join(@dir, "out", "two.html"))
      build({}, incremental: true)
      expect(output("two.html")).to include("second fragment")
      write("_includes/leaf.crv", "leaf arrived\n")
      build({}, incremental: true)
      expect(output("one.html")).to include("leaf arrived")
    ensure
      Jekyll::Generator.instance_variable_get(:@children).delete(generator)
    end
  end

  it "rebuilds a page whose .crv layout comes back after older metadata was rendered once" do
    write("_layouts/plain.crv", "<main>{{ content }}</main>\n")
    write("_includes/part.crv", "part\n")
    write("migrated.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\nfirst\n\n{{ _includes/part.crv }}\n")
    build({}, incremental: true)
    metadata_file = File.join(@dir, "src", ".jekyll-metadata")
    metadata = Marshal.load(File.binread(metadata_file))
    metadata.each_value { |entry| %w[carve_targets carve_watch].each { |field| entry.delete(field) } }
    File.binwrite(metadata_file, Marshal.dump(metadata))
    write("_includes/part.crv", "part edited\n")
    touch_later("_includes/part.crv")
    build({}, incremental: true)
    expect(output("migrated.html")).to include("part edited")
    write("migrated.crv", "---\nlayout: plain\nrender_with_liquid: false\n---\n\nsecond\n\n{{ _includes/part.crv }}\n")
    touch_later("migrated.crv")
    File.delete(File.join(@dir, "src", "_layouts", "plain.crv"))
    build({}, incremental: true)
    write("_layouts/plain.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("migrated.html")).to match(/class="back".*second/m)
  end

  it "leaves a missing tilde include literal" do
    write("tilde.crv", "---\nrender_with_liquid: false\n---\n\n{{ ~nobody-here.crv }}\n")
    build({}, incremental: true)
    expect(output("tilde.html")).to include("{{ ~nobody-here.crv }}")
  end

  def build_with(collections)
    config = Jekyll.configuration(
      "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out"),
      "quiet" => true, "collections" => collections, "carve" => { "includes" => true }
    )
    Jekyll::Site.new(config).process
  end

  it "walks a dependency cycle persisted in the metadata without recursing forever" do
    %w[x.crv y.crv z.crv].each { |name| write(name, "#{name}\n") }
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"),
                                                 "destination" => File.join(@dir, "out"),
                                                 "quiet" => true, "incremental" => true))
    x, y, z = %w[x.crv y.crv z.crv].map { |name| File.join(@dir, "src", name) }
    { x => [y], y => [z], z => [x] }.each do |path, deps|
      site.regenerator.metadata[path] = { "mtime" => File.mtime(path), "deps" => deps }
    end
    touch_later("z.crv")
    expect([x, y, z].map { |path| site.regenerator.modified?(path) }).to eq([true, true, true])
  end

  it "leaves later changed dependencies pending once one answered modified, as Jekyll does" do
    %w[pg.crv f1.crv f2.crv].each { |name| write(name, "#{name}\n") }
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"),
                                                 "destination" => File.join(@dir, "out"),
                                                 "quiet" => true, "incremental" => true))
    page, first, second = %w[pg.crv f1.crv f2.crv].map { |name| File.join(@dir, "src", name) }
    metadata = site.regenerator.metadata
    metadata[page] = { "mtime" => File.mtime(page), "deps" => [first, second] }
    [first, second].each { |path| metadata[path] = { "mtime" => File.mtime(path), "deps" => [] } }
    old = metadata[second]["mtime"]
    touch_later("f1.crv")
    touch_later("f2.crv")
    expect(site.regenerator.modified?(page)).to be(true)
    expect(metadata[second]["mtime"]).to eq(old)
  end

  it "still refuses an include that escapes the root" do
    File.write(File.join(@dir, "outside.crv"), "UNCONTAINED BODY\n")
    write("escape.crv", "---\nrender_with_liquid: false\n---\n\n{{ ../outside.crv }}\n")
    build({})
    expect(output("escape.html")).to include("{{ ../outside.crv }}")
    expect(output("escape.html")).not_to include("UNCONTAINED BODY")
  end

  def drop_and_age_in(include_name, layout, extra)
    write("_includes/frag.crv", "frag\n\n{{ #{include_name} }}\n")
    write("_notes/pg.crv", "---\nlayout: #{layout}\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    build({}, incremental: true, extra: extra)
    write("_includes/frag.crv", "frag alone\n")
    touch_later("_includes/frag.crv")
    build({}, incremental: true, extra: extra)
    page = File.join(@dir, "out", "notes", "pg.html")
    aged = File.mtime(page) - 60
    File.utime(aged, aged, page)
    aged
  end

  def src_link(relative, target)
    path = File.join(@dir, "src", relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.symlink(target, path)
  end

  it "retires a dropped include watch through a layout file the site excludes" do
    write("_layouts/default.html", "<main>{{ content }}</main>\n")
    write("_store/one.crv", "one body\n")
    write("_store/two.crv", "two body\n")
    src_link("_layouts/default.crv", File.join(@dir, "src", "_store", "one.crv"))
    src_link("_includes/excl.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "exclude" => ["default.crv"] }
    aged = drop_and_age_in("excl.crv", "default", extra)
    relink("_layouts/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true, extra: extra)
    expect(File.mtime(File.join(@dir, "out", "notes", "pg.html"))).to eq(aged)
  end

  it "keeps a dropped include watch through a symlinked layouts subdirectory a real one can replace" do
    write("_store/default.crv", "<main>{{ content }}</main>\n")
    src_link("_layouts/parts", File.join(@dir, "src", "_store"))
    src_link("_includes/x.crv", File.join(@dir, "src", "_layouts", "parts", "default.crv"))
    drop_and_age_in("x.crv", "parts/default", {})
    File.delete(File.join(@dir, "src", "_layouts", "parts"))
    write("_layouts/parts/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end
  it "retires a dropped include watch through a hidden subdirectory of the layouts directory" do
    write("_layouts/default.html", "<main>{{ content }}</main>\n")
    write("_x/one.crv", "one body\n")
    write("_x/two.crv", "two body\n")
    src_link("_layouts/.hid/default.crv", File.join(@dir, "src", "_x", "one.crv"))
    src_link("_includes/x.crv", File.join(@dir, "src", "_layouts", ".hid", "default.crv"))
    aged = drop_and_age_in("x.crv", ".hid/default", {})
    relink("_layouts/.hid/default.crv", File.join(@dir, "src", "_x", "two.crv"))
    build({}, incremental: true)
    expect(File.mtime(File.join(@dir, "out", "notes", "pg.html"))).to eq(aged)
  end

  it "keeps a dropped include watch through a layout symlink safe mode still reads" do
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    src_link("_layouts/default.crv", File.join(@dir, "src", "_store", "one.crv"))
    src_link("_includes/lay.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "safe" => true }
    drop_and_age_in("lay.crv", "default", extra)
    same = File.mtime(File.join(@dir, "src", "_store", "one.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    relink("_layouts/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "keeps a dropped include watch through a layout symlink safe mode refuses until it points inside" do
    File.write(File.join(@dir, "one.crv"), "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    src_link("_layouts/default.crv", File.join(@dir, "one.crv"))
    src_link("_includes/out.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "safe" => true }
    drop_and_age_in("out.crv", "default", extra)
    relink("_layouts/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "filters a skipped output's layout with the exclude list of its own build" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_a"))
    File.symlink(File.join(@dir, "src", "_a", "default.crv"), File.join(@dir, "src", "_includes", "lay-a.crv"))
    write("_includes/q.crv", "queue\n\n{{ lay-a.crv }}\n")
    write("twodest.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n\n{{ _includes/q.crv }}\n")
    build_in = lambda do |side, exclude|
      config = Jekyll.configuration(
        "incremental" => true, "source" => File.join(@dir, "src"), "destination" => File.join(@dir, "out-#{side}"),
        "layouts_dir" => "_a", "exclude" => exclude, "quiet" => true, "carve" => { "includes" => true }
      )
      Jekyll::Site.new(config).process
    end
    build_in.call("a", [])
    build_in.call("b", ["default.crv"])
    write("_includes/q.crv", "queue alone\n")
    touch_later("_includes/q.crv")
    build_in.call("a", [])
    touch_later("_includes/q.crv")
    build_in.call("b", ["default.crv"])
    write("_a/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    build_in.call("a", [])
    expect(File.read(File.join(@dir, "out-a", "twodest.html"))).to match(/class="back".*queue alone/m)
  end
  it "counts a layout hop as read when Jekyll's entry filter raises" do
    write("_layouts/default.crv", "<main>{{ content }}</main>\n")
    site = Jekyll::Site.new(Jekyll.configuration("source" => File.join(@dir, "src"), "quiet" => true))
    edges = Jekyll::Carve::IncludeEdges
    rules = edges.layout_filter(site)
    allow_any_instance_of(Jekyll::EntryFilter).to receive(:excluded?).and_raise(Errno::EACCES)
    layout = File.join(@dir, "src", "_layouts", "default.crv")
    expect(edges.layout_file?(layout, ["default"], edges.layout_dirs(site), rules)).to be(true)
  end

  it "keeps a dropped include watch excluded only through a directory of the layout's name" do
    FileUtils.mkdir_p(File.join(@dir, "src", "default.crv"))
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    src_link("_includes/x.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "exclude" => ["default.crv/"] }
    drop_and_age_in("x.crv", "default", extra)
    Dir.rmdir(File.join(@dir, "src", "default.crv"))
    write("_layouts/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "filters layouts with the exclude list the layout reader used, not one a later hook changed" do
    Jekyll::Hooks.register(:site, :post_read) do |site|
      site.exclude << "default.crv" if site.config["carve_spec_exclude_after_read"]
    end
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    src_link("_layouts/default.crv", File.join(@dir, "src", "_store", "one.crv"))
    src_link("_includes/lay.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "carve_spec_exclude_after_read" => true }
    drop_and_age_in("lay.crv", "default", extra)
    same = File.mtime(File.join(@dir, "src", "_store", "one.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    relink("_layouts/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "keeps a dropped include watch an include pattern can admit through a directory of the layout's name" do
    FileUtils.mkdir_p(File.join(@dir, "src", "_layouts"))
    src_link("_includes/x.crv", File.join(@dir, "src", "_layouts", "_default.crv"))
    extra = { "include" => ["_default.crv/"] }
    drop_and_age_in("x.crv", "_default", extra)
    FileUtils.mkdir_p(File.join(@dir, "src", "_default.crv"))
    write("_layouts/_default.crv", "<main class=\"back\">{{ content }}</main>\n")
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end

  it "snapshots the exclude patterns the layout reader used, not ones a later hook changed in place" do
    Jekyll::Hooks.register(:site, :post_read) do |site|
      site.exclude.each { |pattern| pattern.downcase! if pattern == "Default.crv" } if site.config["carve_spec_downcase_after_read"]
    end
    Jekyll::Hooks.register(:site, :post_write) do |site|
      site.exclude.each { |pattern| pattern.replace("Default.crv") if pattern == "default.crv" } if site.config["carve_spec_downcase_after_read"]
    end
    write("_store/one.crv", "<main>{{ content }}</main>\n")
    write("_store/two.crv", "<main class=\"back\">{{ content }}</main>\n")
    src_link("_layouts/default.crv", File.join(@dir, "src", "_store", "one.crv"))
    src_link("_includes/lay.crv", File.join(@dir, "src", "_layouts", "default.crv"))
    extra = { "carve_spec_downcase_after_read" => true, "exclude" => [+"Default.crv"] }
    drop_and_age_in("lay.crv", "default", extra)
    same = File.mtime(File.join(@dir, "src", "_store", "one.crv"))
    File.utime(same, same, File.join(@dir, "src", "_store", "two.crv"))
    relink("_layouts/default.crv", File.join(@dir, "src", "_store", "two.crv"))
    build({}, incremental: true, extra: extra)
    expect(output("notes/pg.html")).to match(/class="back".*frag alone/m)
  end
end
