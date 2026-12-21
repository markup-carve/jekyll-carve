# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Incremental output freshness" do
  include_context "incremental output site"

  it "repeats strict lint until the invalid edit is fixed on a reused site" do
    write("page.crv", "---\n---\nvalid\n")
    build = site("carve" => { "lint" => "strict" })
    build.process
    write("page.crv", "---\n---\n[x](#nope)\n")
    2.times do
      expect { build.process }.to raise_error(Jekyll::Errors::FatalException, /lint finding/)
    end
    write("page.crv", "---\n---\nfixed\n")
    build.process
    expect(File.read(File.join(@out, "page.html"))).to include("fixed")
  end

  def link(path, target)
    file = File.join(@source, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.symlink(File.join(@source, target), "#{file}.new")
    File.rename("#{file}.new", file)
  end

  it "refreshes each destination once after an include link moves" do
    write("_store/one.crv", "one body\n")
    write("_store/two.crv", "two body\n")
    link("_includes/ln.crv", "_store/one.crv")
    write("_notes/pg.crv", "---\nrender_with_liquid: false\n---\n{{ ../_includes/ln.crv }}\n")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest).process }
    link("_includes/ln.crv", "_store/two.crv")
    destinations.reverse_each do |dest|
      site(dest).process
      page = File.join(dest, "notes/pg.html")
      expect(File.read(page)).to include("two body")
      File.utime(1, 1, page)
      site(dest).process
      expect(File.mtime(page)).to eq(Time.at(1))
    end
  end

  def drop_include(**options)
    link("_includes/x.crv", "_layouts/default.crv")
    write("_includes/frag.crv", "frag\n\n{{ x.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n{{ ../_includes/frag.crv }}\n")
    site(**options).process
    write("_includes/frag.crv", "frag alone\n")
    site(**options).process
  end

  it "renders a formerly excluded layout when the filter changes" do
    drop_include("exclude" => ["default.crv"])
    write("_layouts/default.crv", "<main class=\"back\">{{ content }}</main>\n")
    site.process
    expect(File.read(File.join(@out, "notes/pg.html"))).to include('class="back"')
  end

  it "keeps the first pass layout through a more restrictive second pass" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["second_pass_spec"]

      current.exclude << "default.crv"
      current.layouts.merge!(Jekyll::LayoutReader.new(current).read)
    end
    %w[first second].each do |name|
      write("_store/#{name}.crv", "<main class=\"#{name}\">{{ content }}</main>\n")
      File.utime(1, 1, File.join(@source, "_store/#{name}.crv"))
    end
    link("_layouts/default.crv", "_store/first.crv")
    drop_include("second_pass_spec" => true)
    link("_layouts/default.crv", "_store/second.crv")
    site("second_pass_spec" => true).process
    expect(File.read(File.join(@out, "notes/pg.html"))).to include('class="second"')
  end

  it "lets forced documents choose their permalink during rendering" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/hooked/" if doc.site.config["hooked_spec"]
    end
    write("_notes/pg.crv", "---\nregenerate: true\n---\nhello\n")
    2.times { site("hooked_spec" => true).process }
    expect(File.read(File.join(@out, "hooked/index.html"))).to include("hello")
    expect(File).not_to exist(File.join(@out, "notes/pg.html"))
  end

  it "skips an unchanged page whose hook supplies the layout" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.data["layout"] = "default" if page.site.config["hook_layout_spec"]
    end
    write("_layouts/default.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\n---\nhello\n")
    site("hook_layout_spec" => true).process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    site("hook_layout_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "retires a watch excluded by a replacement layout map" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["replace_spec"]

      current.exclude << "default.crv"
      current.layouts = Jekyll::LayoutReader.new(current).read
    end
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    drop_include("replace_spec" => true)
    output = File.join(@out, "notes/pg.html")
    File.utime(1, 1, output)
    link("_includes/x.crv", "_store/missing.crv")
    site("replace_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "retries static writes for fragments visited before a strict failure" do
    write("frag.crv", "old\n")
    write("pg.crv", "---\nrender_with_liquid: false\n---\n{{ frag.crv }}\n")
    write("bad.crv", "---\n---\nok\n")
    build = site("carve" => { "lint" => "strict", "includes" => true })
    build.process
    write("frag.crv", "new\n")
    write("bad.crv", "---\n---\n[x](#nope)\n")
    expect { build.process }.to raise_error(Jekyll::Errors::FatalException)
    write("bad.crv", "---\n---\nfixed\n")
    build.process
    expect(File.read(File.join(@out, "frag.crv"))).to eq("new\n")
  end

  it "compares a render hook's fallback against the original reader selection" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["fallback_spec"]

      page.site.layouts["default"] ||= page.site.layouts["alternate"]
    end
    write("_layouts/alternate.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: default\n---\nhello\n")
    site("fallback_spec" => true).process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    site("fallback_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  %w[replace select].each do |operation|
    it "keeps reader rules when a hook uses #{operation} on the layout map" do
      Jekyll::Hooks.register :site, :post_read do |current|
        next unless current.config["map_spec"] == operation

        current.exclude << "default.crv"
        loaded = Jekyll::LayoutReader.new(current).read
        if operation == "replace"
          current.layouts.replace(loaded)
        else
          current.layouts = loaded.select { true }
        end
      end
      write("_layouts/default.crv", "<main>{{ content }}</main>")
      drop_include("map_spec" => operation)
      output = File.join(@out, "notes/pg.html")
      File.utime(1, 1, output)
      link("_includes/x.crv", "_store/missing.crv")
      site("map_spec" => operation).process
      expect(File.mtime(output)).to eq(Time.at(1))
    end
  end

  def layout_pair
    %w[one two].each do |name|
      write("_store/#{name}.html", "<#{name}>{{ content }}</#{name}>")
      File.utime(1, 1, File.join(@source, "_store/#{name}.html"))
    end
    link("_layouts/alpha.html", "_store/one.html")
  end

  it "observes a second reader in a site pre-render hook" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["late_reader_spec"]

      current.exclude.delete("alpha.html")
      current.layouts = Jekyll::LayoutReader.new(current).read
    end
    layout_pair
    write("pg.crv", "---\nlayout: alpha\n---\nhello\n")
    site("late_reader_spec" => true, "exclude" => ["alpha.html"]).process
    link("_layouts/alpha.html", "_store/two.html")
    site("late_reader_spec" => true, "exclude" => ["alpha.html"]).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<two>")
  end

  it "remembers the alias used by each page" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["alias_spec"]

      page.site.layouts["base"] = page.site.layouts[page.data["pick"]]
    end
    layout_pair
    write("_layouts/beta.html", "<main>{{ content }}</main>")
    %w[alpha beta].each { |name| write("#{name}.crv", "---\nlayout: base\npick: #{name}\n---\nhello\n") }
    site("alias_spec" => true).process
    link("_layouts/alpha.html", "_store/two.html")
    site("alias_spec" => true).process
    expect(File.read(File.join(@out, "alpha.html"))).to include("<two>")
  end

  it "applies a replacement reader's exclusions to a retained child's missing parent" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["parent_spec"]

      child = current.layouts["child"]
      current.exclude << "default.crv"
      current.layouts = Jekyll::LayoutReader.new(current).read.merge("child" => child)
    end
    write("_layouts/child.html", "---\nlayout: default\n---\n{{ content }}")
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    link("_includes/x.crv", "_layouts/default.crv")
    write("_includes/frag.crv", "frag\n\n{{ x.crv }}\n")
    write("pg.crv", "---\nlayout: child\nrender_with_liquid: false\n---\n{{ _includes/frag.crv }}\n")
    site("parent_spec" => true).process
    write("_includes/frag.crv", "frag alone\n")
    site("parent_spec" => true).process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    link("_includes/x.crv", "_store/missing.crv")
    site("parent_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  %w[reader renderer copy].each do |mode|
    it "observes a layout supplied by a hook through #{mode}" do
      skip "requires Page#renderer" if mode == "renderer" && !Jekyll::Page.method_defined?(:renderer)
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["layout_mode_spec"] == mode

        case mode
        when "reader"
          page.site.layouts["base"] = Jekyll::LayoutReader.new(page.site).read["alpha"]
        when "renderer"
          page.renderer.layouts = { "base" => page.site.layouts["alpha"] }
        when "copy"
          page.site.layouts["base"] = page.site.layouts["alpha"].dup
        end
      end
      layout_pair
      write("pg.crv", "---\nlayout: base\n---\nhello\n")
      site("layout_mode_spec" => mode).process
      link("_layouts/alpha.html", "_store/two.html")
      site("layout_mode_spec" => mode).process
      expect(File.read(File.join(@out, "pg.html"))).to include("<two>")
    end
  end

  it "ignores a symbol alias for a requested layout when an include is dropped" do
    Jekyll::Hooks.register :site, :post_read do |current|
      current.layouts[:alt] = current.layouts["default"] if current.config["symbol_spec"]
    end
    write("_layouts/default.html", "<main>{{ content }}</main>")
    drop_include("symbol_spec" => true)
    expect(File.read(File.join(@out, "notes/pg.html"))).to include("frag alone")
  end

  it "does not watch a layout named none for an opted-out page" do
    write("pg.crv", "---\nlayout: none\n---\nhello\n")
    site.process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    write("_layouts/none.html", "<main>{{ content }}</main>")
    site.process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "invalidates each destination when the page itself changes" do
    write("pg.crv", "---\n---\nold\n")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest).process }
    write("pg.crv", "---\n---\nnew\n")
    File.utime(10, 10, File.join(@source, "pg.crv"))
    destinations.reverse_each do |dest|
      site(dest).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "tracks a layout constructed directly in a page hook" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["direct_spec"]

      page.site.layouts["base"] = Jekyll::Layout.new(page.site, page.site.in_source_dir("_layouts"), "alpha.html")
    end
    layout_pair
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    site("direct_spec" => true).process
    link("_layouts/alpha.html", "_store/two.html")
    site("direct_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<two>")
  end

  it "follows distinct renderer and site layouts sharing the same name" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["same_name_spec"]

      page.renderer.layouts = { "base" => page.site.layouts["inner"] }
    end
    write("_layouts/inner.html", "---\nlayout: base\n---\n{{ content }}")
    write("_layouts/base.html", "---\nlayout: outer\n---\n{{ content }}")
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    site("same_name_spec" => true).process
    write("_layouts/outer.html", "<main>{{ content }}</main>")
    site("same_name_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "ignores discarded unrestricted reader passes" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["discard_spec"]

      current.exclude = current.exclude - ["default.crv"]
      raise "discarded reader still restricted" unless Jekyll::LayoutReader.new(current).read.key?("default")
    end
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    drop_include("discard_spec" => true, "exclude" => ["default.crv"])
    output = File.join(@out, "notes/pg.html")
    File.utime(1, 1, output)
    link("_includes/x.crv", "_store/missing.crv")
    site("discard_spec" => true, "exclude" => ["default.crv"]).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "allows a plugin to render a page before the site renders" do
    write("pg.crv", "---\n---\nhello\n")
    build = site
    build.read
    page = build.pages.first
    page.render(build.layouts, build.site_payload)
    expect(page.output).to include("hello")
  end

  it "refreshes an older destination after migrating shared metadata" do
    write("pg.crv", "---\n---\nold\n")
    second = "#{@out}2"
    site.process
    site(second).process
    file = File.join(@source, ".jekyll-metadata")
    metadata = Marshal.load(File.binread(file))
    metadata.each_value { |entry| entry.delete("carve_outputs") }
    File.binwrite(file, Marshal.dump(metadata))
    write("pg.crv", "---\n---\nnew\n")
    File.utime(10, 10, File.join(@source, "pg.crv"))
    site.process
    site(second).process
    expect(File.read(File.join(second, "pg.html"))).to include("new")
  end

  it "checks the renderer selection made by a site hook" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["preferred_spec"]

      current.pages.first.renderer.layouts = { "base" => current.layouts["preferred"] || current.layouts["fallback"] }
    end
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    site("preferred_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("preferred_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "distinguishes a newly registered layout from a missing one" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["custom_spec"] && File.exist?(current.in_source_dir("_custom/new.html"))

      current.layouts["custom"] = Jekyll::Layout.new(current, current.in_source_dir("_custom"), "new.html")
    end
    write("pg.crv", "---\nlayout: custom\n---\nhello\n")
    site("custom_spec" => true).process
    write("_custom/new.html", "<article>{{ content }}</article>")
    site("custom_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "keeps a failed destination pending when the retry writes elsewhere" do
    write("pg.crv", "---\n---\nold\n")
    write("bad.crv", "---\n---\nok\n")
    first = "#{@out}-first"
    second = "#{@out}-second"
    FileUtils.mkdir_p([first, second])
    switch = lambda do |dest|
      File.symlink(dest, "#{@out}.new")
      File.rename("#{@out}.new", @out)
    end
    switch.call(first)
    build = site("carve" => { "lint" => "strict" })
    build.process
    write("pg.crv", "---\n---\nnew\n")
    write("bad.crv", "---\n---\n[x](#nope)\n")
    expect { build.process }.to raise_error(Jekyll::Errors::FatalException)
    switch.call(second)
    write("bad.crv", "---\n---\nok\n")
    build.process
    switch.call(first)
    build.process
    expect(File.read(File.join(first, "pg.html"))).to include("new")
  end

  it "compares the layout requested by a site hook before page hooks" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["request_spec"]

      current.pages.first.data["layout"] = current.layouts.key?("preferred") ? "preferred" : "fallback"
    end
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\n---\nhello\n")
    site("request_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("request_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "does not settle an output from a standalone render" do
    Jekyll::Hooks.register :site, :post_read do |current|
      current.pages.first.render(current.layouts, current.site_payload) if current.config["standalone_spec"]
    end
    layout_pair
    write("pg.crv", "---\nlayout: alpha\n---\nhello\n")
    site.process
    site("standalone_spec" => true).process
    link("_layouts/alpha.html", "_store/two.html")
    site.process
    expect(File.read(File.join(@out, "pg.html"))).to include("<two>")
  end

  it "uses the raw parent key for a plugin layout" do
    Jekyll::Hooks.register :site, :post_read do |current|
      current.layouts[1] = current.layouts["outer"] if current.config["integer_spec"]
    end
    write("_layouts/child.html", "---\nlayout: 1\n---\n{{ content }}")
    write("_layouts/outer.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    site.process
    site("integer_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "refreshes Liquid includes inside a Carve page's layout in both destinations" do
    write("_layouts/default.html", "{% include header.html %}{{ content }}")
    write("_includes/header.html", "old")
    write("pg.crv", "---\nlayout: default\n---\nhello\n")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest).process }
    write("_includes/header.html", "new")
    destinations.reverse_each do |dest|
      site(dest).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "observes the original request when a page hook picks a fallback" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["pick_spec"]

      page.data["layout"] = "fallback" unless page.site.layouts["preferred"]
    end
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: preferred\n---\nhello\n")
    site("pick_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("pick_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "persists only the initial layout's string lookup key" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["object_spec"]

      identifier = Object.new
      identifier.define_singleton_method(:to_s) { "default" }
      current.pages.first.data["layout"] = identifier
    end
    write("_layouts/default.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\n---\nhello\n")
    site("object_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "retries static writes at the failed destination after another one succeeds" do
    write("frag.crv", "old\n")
    write("pg.crv", "---\nrender_with_liquid: false\n---\n{{ frag.crv }}\n")
    write("bad.crv", "---\n---\nok\n")
    first = "#{@out}-first"
    second = "#{@out}-second"
    FileUtils.mkdir_p([first, second])
    File.symlink(first, @out)
    build = site("carve" => { "lint" => "strict", "includes" => true })
    build.process
    write("frag.crv", "new\n")
    write("bad.crv", "---\n---\n[x](#nope)\n")
    expect { build.process }.to raise_error(Jekyll::Errors::FatalException)
    File.symlink(second, "#{@out}.new")
    File.rename("#{@out}.new", @out)
    write("bad.crv", "---\n---\nok\n")
    build.process
    File.symlink(first, "#{@out}.new")
    File.rename("#{@out}.new", @out)
    build.process
    expect(File.read(File.join(first, "frag.crv"))).to eq("new\n")
  end

  it "ignores a remapped site name when the renderer holds the original layout" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["remap_spec"]

      current.pages.first.renderer.layouts = { "base" => current.layouts["alpha"] }
      current.layouts["alpha"] = current.layouts["beta"]
    end
    layout_pair
    write("_layouts/beta.html", "old")
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    site("remap_spec" => true).process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    write("_layouts/beta.html", "new")
    site("remap_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "captures dependencies added by high priority hooks in both destinations" do
    Jekyll::Hooks.register :pages, :pre_render, priority: :high do |page|
      next unless page.site.config["early_spec"]

      data = page.site.in_source_dir("_custom/value")
      page.site.regenerator.add_dependency(page.site.in_source_dir(page.relative_path), data)
      page.content = File.read(data)
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/value", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "early_spec" => true).process }
    write("_custom/value", "new")
    destinations.reverse_each do |dest|
      site(dest, "early_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "refreshes an alias after the original layout is excluded" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.site.layouts["base"] = page.site.layouts["alpha"] if page.site.config["exclude_alias_spec"]
    end
    write("_layouts/alpha.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    site("exclude_alias_spec" => true).process
    site("exclude_alias_spec" => true, "exclude" => ["alpha.html"]).process
    expect(File.read(File.join(@out, "pg.html"))).not_to include("<main>")
  end

  it "serializes a parent key supplied as a String subclass" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["subclass_spec"]

      current.layouts["child"].data["layout"] = Class.new(String).new("outer")
    end
    write("_layouts/child.html", "{{ content }}")
    write("_layouts/outer.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    site("subclass_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "observes parent changes made by a site hook" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["parent_choice_spec"]

      current.layouts["child"].data["layout"] = current.layouts.key?("preferred") ? "preferred" : "fallback"
    end
    write("_layouts/child.html", "{{ content }}")
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    site("parent_choice_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("parent_choice_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "observes Pathname dependencies independently in both destinations" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["pathname_spec"]

      path = Pathname.new(page.site.in_source_dir("_custom/data"))
      page.site.regenerator.add_dependency(page.site.in_source_dir(page.relative_path), path)
      page.content = path.read
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/data", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "pathname_spec" => true).process }
    write("_custom/data", "new")
    destinations.reverse_each do |dest|
      site(dest, "pathname_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "retains the include state seen before a post-render swap" do
    Jekyll::Hooks.register :pages, :post_render do |page|
      next unless page.site.config["swap_spec"]

      path = page.site.in_source_dir("_includes/header.html")
      File.symlink(page.site.in_source_dir("_store/two.html"), "#{path}.new")
      File.rename("#{path}.new", path)
    end
    layout_pair
    link("_includes/header.html", "_store/one.html")
    write("pg.crv", "---\n---\n{% include header.html %}\n")
    site("swap_spec" => true).process
    site.process
    expect(File.read(File.join(@out, "pg.html"))).to include("two")
  end

  it "keeps replacement rules on a duplicated layout map" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["dup_spec"]

      current.exclude << "default.crv"
      current.layouts = current.layouts.dup.replace(Jekyll::LayoutReader.new(current).read)
    end
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    drop_include("dup_spec" => true)
    output = File.join(@out, "notes/pg.html")
    File.utime(1, 1, output)
    link("_includes/x.crv", "_store/missing.crv")
    site("dup_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "recognizes a previously missing date-keyed parent" do
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["date_spec"]

      current.layouts["child"].data["layout"] = Date.new(2024, 1, 2)
      current.layouts[Date.new(2024, 1, 2)] = current.layouts["outer"] if current.config["supply_spec"]
    end
    write("_layouts/child.html", "{{ content }}")
    write("_layouts/outer.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    site("date_spec" => true).process
    site("date_spec" => true, "supply_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "loads persisted choices before the configured plugin is required" do
    write("_layouts/default.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: default\n---\nhello\n")
    script = <<~'RUBY'
      require "jekyll"
      build = Jekyll::Site.new(Jekyll.configuration(
        "source" => ARGV[0], "destination" => ARGV[1], "quiet" => true,
        "incremental" => true, "plugins" => ["jekyll-carve"]
      ))
      build.process
    RUBY
    run = -> { system(RbConfig.ruby, "-I#{File.expand_path('../lib', __dir__)}", "-e", script, @source, @out) }
    expect(run.call).to be(true)
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    expect(run.call).to be(true)
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "records dependencies added in a site post-render hook" do
    Jekyll::Hooks.register :site, :post_render do |current|
      next unless current.config["site_dep_spec"]

      page = current.pages.first
      path = current.in_source_dir("_custom/data")
      current.regenerator.add_dependency(current.in_source_dir(page.relative_path), path)
      page.output = "#{page.output}#{File.read(path)}"
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/data", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "site_dep_spec" => true).process }
    write("_custom/data", "new")
    destinations.reverse_each do |dest|
      site(dest, "site_dep_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "observes layout choices made by an earlier page" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["earlier_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["earlier_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["preferred"] || page.site.layouts["fallback"]
    end
    write("a.md", "---\nregenerate: true\n---\nfirst\n")
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    site("earlier_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("earlier_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "distinguishes integer and floating point parent keys" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["numeric_spec"]

      current.layouts[1] = current.layouts["first"]
      current.layouts[1.0] = current.layouts["second"]
      current.layouts["child"].data["layout"] = current.config["numeric_spec"]
    end
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    write("_layouts/child.html", "{{ content }}")
    write("_layouts/first.html", "<main>{{ content }}</main>")
    write("_layouts/second.html", "<article>{{ content }}</article>")
    site("numeric_spec" => 1).process
    site("numeric_spec" => 1.0).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "tracks include_relative inside a custom collections directory" do
    write("content/_notes/x.crv", "---\n---\n{% include_relative part.html %}")
    write("content/_notes/part.html", "old")
    site("collections_dir" => "content").process
    write("content/_notes/part.html", "new")
    site("collections_dir" => "content").process
    expect(File.read(File.join(@out, "notes/x.html"))).to include("new")
  end

  it "keeps transitive plugin dependencies for each destination" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["graph_spec"]

      partial = page.site.in_source_dir("_custom/partial")
      data = page.site.in_source_dir("_custom/data")
      page.site.regenerator.add_dependency(page.site.in_source_dir(page.relative_path), partial)
      page.site.regenerator.add_dependency(partial, data)
      page.content = File.read(data)
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/partial", "partial")
    write("_custom/data", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "graph_spec" => true).process }
    write("_custom/data", "new")
    destinations.reverse_each do |dest|
      site(dest, "graph_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "keeps missing names eligible through a less restrictive merged reader" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["merged_reader_spec"]

      doc.site.exclude = doc.site.exclude - ["default.crv"]
      doc.site.layouts.merge!(Jekyll::LayoutReader.new(doc.site).read)
    end
    opts = { "merged_reader_spec" => true, "exclude" => ["default.crv"] }
    drop_include(**opts)
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    site(**opts).process
    expect(File.read(File.join(@out, "notes/pg.html"))).to include("<main>")
  end

  it "settles merged-reader layout ties independently in each destination" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["merged_dest_spec"]

      doc.site.exclude = doc.site.exclude - ["default.crv"]
      doc.site.layouts.merge!(Jekyll::LayoutReader.new(doc.site).read)
    end
    opts = { "merged_dest_spec" => true, "exclude" => ["default.crv"] }
    link("_includes/x.crv", "_layouts/default.crv")
    write("_includes/frag.crv", "frag\n\n{{ x.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: default\nrender_with_liquid: false\n---\n{{ ../_includes/frag.crv }}\n")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, **opts).process }
    write("_includes/frag.crv", "frag alone\n")
    destinations.each { |dest| site(dest, **opts).process }
    write("_layouts/default.crv", "<main>{{ content }}</main>")
    destinations.each do |dest|
      site(dest, **opts).process
      expect(File.read(File.join(dest, "notes/pg.html"))).to include("<main>")
    end
  end
end
