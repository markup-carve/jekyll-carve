# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Incremental dependencies across renders" do
  include_context "incremental output site"

  it "ignores a numeric front matter path as a dependency alias" do
    write("pg.crv", "---\npath: 123\n---\nhello\n")
    site.process
    expect(File.read(File.join(@out, "pg.html"))).to include("hello")
  end

  it "tracks a missing parent sharing the renderer's initial name" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["same_key_spec"]

      current.pages.first.renderer.layouts = { "base" => current.layouts["inner"] }
    end
    write("pg.crv", "---\nlayout: base\n---\nhello\n")
    write("_layouts/inner.html", "---\nlayout: base\n---\n{{ content }}")
    site("same_key_spec" => true).process
    write("_layouts/base.html", "<main>{{ content }}</main>")
    site("same_key_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  %w[layout page].each do |kind|
    it "traverses a rendered #{kind}'s own dependencies" do
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["edge_spec"] == kind

        current = page.site
        data = current.in_source_dir("_custom/data")
        key = current.in_source_dir(page.relative_path)
        middle = current.in_source_dir(kind == "layout" ? "_layouts/base.html" : "b.crv")
        if kind == "layout" || page.name == "b.crv"
          current.regenerator.add_dependency(middle, data)
        else
          current.regenerator.add_dependency(key, middle)
        end
        page.content = File.read(data)
      end
      write("a.crv", "---\nlayout: base\n---\nhello\n")
      write("_layouts/base.html", "{{ content }}")
      write("b.crv", "---\n---\nhello\n") if kind == "page"
      write("_custom/data", "old")
      destinations = [@out, "#{@out}2"]
      destinations.each { |dest| site(dest, "edge_spec" => kind).process }
      write("_custom/data", "new")
      destinations.reverse_each do |dest|
        site(dest, "edge_spec" => kind).process
        expect(File.read(File.join(dest, "a.html"))).to include("new")
      end
    end
  end

  it "tracks a Liquid header registered under a collection-prefixed page key" do
    write("pg.crv", "---\ncollection: news\n---\n{% include header.html %}")
    write("_includes/header.html", "old")
    site("collections_dir" => "content").process
    write("_includes/header.html", "new")
    site("collections_dir" => "content").process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "remembers the shared template used before a file swap" do
    Jekyll::Hooks.register :pages, :post_render do |page|
      next unless page.site.config["cached_spec"]

      source = page.site.in_source_dir("_includes/replacement.html")
      File.rename(source, page.site.in_source_dir("_includes/header.html")) if File.exist?(source)
    end
    %w[a b].each { |name| write("#{name}.crv", "---\n---\n{% include header.html %}") }
    write("_includes/header.html", "old")
    write("_includes/replacement.html", "new")
    %w[header replacement].each { |name| File.utime(1, 1, File.join(@source, "_includes/#{name}.html")) }
    site("cached_spec" => true).process
    site.process
    %w[a b].each { |name| expect(File.read(File.join(@out, "#{name}.html"))).to include("new") }
  end

  it "checks a hook-supplied request after earlier pages change the map" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["hook_map_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["hook_map_spec"]

      if page.name == "a.md"
        page.site.layouts["base"] = page.site.layouts["preferred"] || page.site.layouts["fallback"]
      else
        page.data["layout"] = "base"
      end
    end
    write("a.md", "---\nregenerate: true\n---\nhello\n")
    write("pg.crv", "---\n---\nhello\n")
    write("_layouts/fallback.html", "<main>{{ content }}</main>")
    site("hook_map_spec" => true).process
    write("_layouts/preferred.html", "<article>{{ content }}</article>")
    site("hook_map_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<article>")
  end

  it "preserves a skipped page's watched link in its consumer" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["skipped_spec"] && page.name == "a.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("a.crv"), page.site.in_source_dir("b.crv"))
      page.content = File.read(page.site.in_source_dir("_includes/link.crv"))
    end
    write("a.crv", "---\n---\nhello\n")
    write("b.crv", "---\nrender_with_liquid: false\n---\n{{ _includes/link.crv }}")
    write("_includes/one.crv", "old")
    write("_includes/two.crv", "new")
    path = File.join(@source, "_includes/link.crv")
    File.symlink("one.crv", path)
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "skipped_spec" => true).process }
    File.utime(1, 1, File.join(@source, "a.crv"))
    site("skipped_spec" => true).process
    File.symlink("two.crv", "#{path}.new")
    File.rename("#{path}.new", path)
    destinations.reverse_each do |dest|
      site(dest, "skipped_spec" => true).process
      expect(File.read(File.join(dest, "a.html"))).to include("new")
    end
  end

  it "invalidates a consumer before a dependency with a newly available layout renders" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["consumer_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["consumer_spec"] && page.name == "a.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("a.crv"), page.site.in_source_dir("z.crv"))
      page.content = page.site.layouts.key?("late") ? "new" : "old"
    end
    write("a.crv", "---\n---\nhello\n")
    write("z.crv", "---\nlayout: late\n---\nhello\n")
    site("consumer_spec" => true).process
    write("_layouts/late.html", "<main>{{ content }}</main>")
    site("consumer_spec" => true).process
    expect(File.read(File.join(@out, "a.html"))).to include("new")
  end

  it "uses typed layout data keys even though placement stringifies them" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.first.data["layout"] = current.config["data_key_spec"] if current.config["data_key_spec"]
    end
    write("pg.crv", "---\n---\nvalue {{ layout.label }}\n")
    write("_layouts/1.html", "---\nlabel: new\n---\n{{ content }}")
    site("data_key_spec" => 1).process
    site("data_key_spec" => "1").process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "records only direct page edges in a chain" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["chain_spec"]

      index = page.name.to_i
      next if index == 19

      page.site.regenerator.add_dependency(page.site.in_source_dir(page.name), page.site.in_source_dir("#{index + 1}.crv"))
    end
    20.times { |index| write("#{index}.crv", "---\n---\nhello\n") }
    build = site("chain_spec" => true)
    build.process
    count = build.regenerator.metadata.values.sum do |entry|
      entry.fetch("carve_outputs", {}).values.sum { |snapshot| snapshot["includes"].size + snapshot["indirect"].size }
    end
    expect(count).to eq(19)
  end

  it "compares parent settings from before the document hook" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.site.layouts["wrapper"].data["layout"] = "shell" if page.site.config["wrapper_spec"]
    end
    write("pg.crv", "---\nlayout: child\n---\nhello\n")
    write("_layouts/child.html", "---\nlayout: wrapper\n---\n{{ content }}")
    write("_layouts/wrapper.html", "{{ content }}")
    write("_layouts/shell.html", "<main>{{ content }}</main>")
    site("wrapper_spec" => true).process
    output = File.join(@out, "pg.html")
    File.utime(1, 1, output)
    site("wrapper_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "retains inputs from an unwritten collection document" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["unwritten_spec"]

      page.site.regenerator.add_dependency(page.site.in_source_dir("pg.crv"), page.site.in_source_dir("_notes/n.crv"))
      page.content = File.read(page.site.in_source_dir("_includes/frag.crv"))
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_notes/n.crv", "---\nrender_with_liquid: false\n---\n{{ ../_includes/frag.crv }}")
    write("_includes/frag.crv", "old")
    config = { "unwritten_spec" => true, "collections" => { "notes" => { "output" => false } } }
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, **config).process }
    write("_includes/frag.crv", "new")
    destinations.reverse_each do |dest|
      site(dest, **config).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "propagates a changed request to consumers of a rendered page" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["propagate_spec"]

      current.pages.sort_by!(&:name)
      current.pages.last.data["layout"] = current.layouts.key?("preferred") ? "preferred" : "fallback"
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["propagate_spec"] && page.name == "a.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("a.crv"), page.site.in_source_dir("z.crv"))
      page.content = page.site.pages.last.data["layout"]
    end
    %w[a z].each { |name| write("#{name}.crv", "---\n---\nhello\n") }
    write("_layouts/fallback.html", "{{ content }}")
    site("propagate_spec" => true).process
    write("_layouts/preferred.html", "{{ content }}")
    site("propagate_spec" => true).process
    expect(File.read(File.join(@out, "a.html"))).to include("preferred")
  end

  it "observes the file behind the raw Liquid layout key" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["raw_spec"]

      current.layouts[1] = current.layouts["data"]
    end
    write("pg.crv", "---\nlayout: 1\n---\nvalue {{ layout.label }}\n")
    write("_layouts/data.html", "---\nlabel: old\n---\n{{ content }}")
    site("raw_spec" => true).process
    write("_layouts/data.html", "---\nlabel: new\n---\n{{ content }}")
    site("raw_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "refreshes an include when a higher-priority file becomes available" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["priority_spec"]

      current.includes_load_paths << current.in_source_dir("_theme")
    end
    write("pg.crv", "---\n---\n{% include header.html %}")
    write("_theme/header.html", "old")
    site("priority_spec" => true).process
    write("_includes/header.html", "new")
    site("priority_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "checks Liquid data even when placement is disabled" do
    write("pg.crv", "---\nlayout: none\n---\nvalue {{ layout.label }}")
    write("_layouts/none.html", "---\nlabel: old\n---\n{{ content }}")
    site.process
    write("_layouts/none.html", "---\nlabel: new\n---\n{{ content }}")
    site.process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "propagates a dependency moving to a new permalink" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["moved_spec"]

      current.pages.sort_by!(&:name)
      current.pages.last.data["permalink"] = current.config["moved_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["moved_spec"] && page.name == "a.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("a.crv"), page.site.in_source_dir("z.crv"))
      page.content = page.site.pages.last.data["permalink"]
    end
    %w[a z].each { |name| write("#{name}.crv", "---\n---\nhello\n") }
    site("moved_spec" => "/before/").process
    site("moved_spec" => "/after/").process
    expect(File.read(File.join(@out, "a.html"))).to include("after")
  end

  it "invalidates a consumer when a dependency returns to an old URL" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["return_spec"]

      current.pages.sort_by!(&:name)
      current.pages.last.data["permalink"] = current.config["return_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["return_spec"] && page.name == "a.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("a.crv"), page.site.in_source_dir("z.crv"))
      page.content = page.site.pages.last.data["permalink"]
    end
    %w[a z].each { |name| write("#{name}.crv", "---\n---\nhello\n") }
    %w[before after before].each do |name|
      site("return_spec" => "/#{name}/").process
      expect(File.read(File.join(@out, "a.html"))).to include(name)
    end
  end

  it "does not prime the extension of a forced document with a custom renderer" do
    skip "requires Document#renderer" unless Jekyll::Document.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["extension_spec"]

      current.collections["notes"].docs.last.renderer.layouts = current.layouts
    end
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/hooked.xml" if doc.site.config["extension_spec"] && doc.data["regenerate"]
    end
    write("_notes/a.crv", "---\n---\nhello\n")
    write("_notes/z.crv", "---\nregenerate: true\n---\nhello\n")
    2.times { site("extension_spec" => true).process }
    expect(File).to exist(File.join(@out, "hooked.xml"))
  end

  it "uses the cached fallback's original candidate states" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.includes_load_paths << current.in_source_dir("_theme") if current.config["cached_priority_spec"]
    end
    Jekyll::Hooks.register :pages, :post_render do |page|
      next unless page.site.config["cached_priority_spec"]

      source = page.site.in_source_dir("_includes/replacement.html")
      File.rename(source, page.site.in_source_dir("_includes/header.html")) if File.exist?(source)
    end
    %w[a b].each { |name| write("#{name}.crv", "---\n---\n{% include header.html %}") }
    write("_theme/header.html", "old")
    write("_includes/replacement.html", "new")
    2.times { site("cached_priority_spec" => true).process }
    %w[a b].each { |name| expect(File.read(File.join(@out, "#{name}.html"))).to include("new") }
  end

  it "invalidates earlier owners when two sources swap URLs and swap back" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["swap_urls_spec"]

      pages = current.pages.sort_by(&:name)
      pages.reverse! if current.config["swap_urls_spec"] == "reverse"
      pages.each_with_index { |page, index| page.data["permalink"] = "/#{index}.html" }
    end
    %w[a b].each { |name| write("#{name}.crv", "---\n---\nbody #{name}\n") }
    %w[normal reverse normal].each do |order|
      site("swap_urls_spec" => order).process
      expected = order == "normal" ? "a" : "b"
      expect(File.read(File.join(@out, "0.html"))).to include("body #{expected}")
    end
  end

  it "propagates newly available layouts on an unwritten document" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["hidden_layout_spec"]

      page.site.regenerator.add_dependency(page.site.in_source_dir("pg.crv"), page.site.in_source_dir("_notes/n.crv"))
      page.content = page.site.layouts.key?("late") ? "new" : "old"
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_notes/n.crv", "---\nlayout: late\n---\nhello\n")
    config = { "hidden_layout_spec" => true, "collections" => { "notes" => { "output" => false } } }
    site(**config).process
    write("_layouts/late.html", "<main>{{ content }}</main>")
    site(**config).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "invalidates a snapshot after a static file overwrites the output" do
    write("pg.crv", "---\n---\nrendered\n")
    write("pg.html", "static")
    site("exclude" => ["pg.html"]).process
    site("exclude" => ["pg.crv"]).process
    expect(File.read(File.join(@out, "pg.html"))).to eq("static")
    site("exclude" => ["pg.html"]).process
    expect(File.read(File.join(@out, "pg.html"))).to include("rendered")
  end

  it "checks new site registrations independently of shared metadata" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["registration_spec"]

      path = current.in_source_dir("_custom/new")
      path = current.in_source_dir("_custom/old") unless File.exist?(path)
      current.regenerator.add_dependency(current.in_source_dir("pg.crv"), path)
      current.pages.first.content = File.read(path)
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/old", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "registration_spec" => true).process }
    write("_custom/new", "new")
    destinations.reverse_each do |dest|
      site(dest, "registration_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "tracks Liquid data introduced by a late hook" do
    Jekyll::Hooks.register :pages, :pre_render, priority: :low do |page|
      page.content = "label {{ layout.label }}" if page.site.config["late_data_spec"]
    end
    write("pg.crv", "---\nlayout: none\n---\nhello\n")
    write("_layouts/none.html", "---\nlabel: old\n---\n{{ content }}")
    site("late_data_spec" => true).process
    write("_layouts/none.html", "---\nlabel: new\n---\n{{ content }}")
    site("late_data_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "settles only once when the collection and hook owner are both documents" do
    write("_documents/x.crv", "---\n---\nhello\n")
    options = { "collections" => { "documents" => { "output" => true } } }
    site(**options).process
    output = File.join(@out, "documents/x.html")
    File.utime(1, 1, output)
    site(**options).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "retains write ordering for conflicting URLs" do
    %w[a b].each { |name| write("#{name}.crv", "---\npermalink: /pg.html\n---\nbody #{name}\n") }
    results = Array.new(3) do
      site.process
      File.read(File.join(@out, "pg.html"))
    end
    expect(results.uniq.length).to eq(1)
  end

  it "invalidates changes in transitive site registrations" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["transitive_spec"]

      path = current.in_source_dir("_custom/new")
      path = current.in_source_dir("_custom/old") unless File.exist?(path)
      middle = current.in_source_dir("_custom/middle")
      current.regenerator.add_dependency(current.in_source_dir("pg.crv"), middle)
      current.regenerator.add_dependency(middle, path)
      current.pages.first.content = File.read(path)
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/middle", "middle")
    write("_custom/old", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "transitive_spec" => true).process }
    write("_custom/new", "new")
    destinations.reverse_each do |dest|
      site(dest, "transitive_spec" => true).process
      expect(File.read(File.join(dest, "pg.html"))).to include("new")
    end
  end

  it "checks rule changes for a renderer supplied by another reader" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["extra_filter_spec"]

      page.site.exclude = page.site.exclude - ["*.html"]
      page.renderer.layouts = Jekyll::LayoutReader.new(page.site).read
    end
    write("pg.crv", "---\nlayout: default\n---\nhello\n")
    write("_layouts/default.html", "<main>{{ content }}</main>")
    site("extra_filter_spec" => true, "exclude" => ["*.html"]).process
    output = File.join(@out, "pg.html")
    expect(File.read(output)).to include("<main>")
    site("extra_filter_spec" => true, "exclude" => ["*.html", "default.html"]).process
    expect(File.read(output)).not_to include("<main>")
  end

  it "keeps the later reader when its exclusions temporarily match" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["matching_filter_spec"]

      page.site.exclude = page.site.exclude - ["*.html"]
      page.renderer.layouts = Jekyll::LayoutReader.new(page.site).read
    end
    write("pg.crv", "---\nlayout: default\n---\nhello\n")
    write("_layouts/default.html", "<main>{{ content }}</main>")
    ["*.html", "default.html", "*.html"].each do |rule|
      site("matching_filter_spec" => true, "exclude" => [rule]).process
      expect(File.read(File.join(@out, "pg.html")).include?("<main>")).to eq(rule == "*.html")
    end
  end

  ["pg.html", "pg.md"].each do |other|
    it "retains write order when #{other} competes with a Carve page" do
      write("pg.crv", "---\n---\ncarved\n")
      write(other, other == "pg.html" ? "static" : "---\n---\nmarkdown\n")
      site.process
      output = File.join(@out, "pg.html")
      first = File.read(output)
      2.times do
        site.process
        expect(File.read(output)).to eq(first)
      end
    end
  end

  it "observes an upstream source returning after exclusion" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["returning_spec"] && page.name == "pg.crv"

      page.site.regenerator.add_dependency(page.site.in_source_dir("pg.crv"), page.site.in_source_dir("z.crv"))
      page.content = page.site.pages.map(&:name).include?("z.crv") ? "visible" : "missing"
    end
    write("pg.crv", "---\n---\nhello\n")
    write("z.crv", "---\n---\nother\n")
    [[], ["z.crv"], []].each do |excluded|
      site("returning_spec" => true, "exclude" => excluded.dup).process
      expect(File.read(File.join(@out, "pg.html"))).to include(excluded.empty? ? "visible" : "missing")
    end
  end

  it "stores plain paths for registrations made with anonymous string subclasses" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["anonymous_path_spec"]

      path = Class.new(String).new(current.in_source_dir("_custom/data"))
      current.regenerator.add_dependency(current.in_source_dir("pg.crv"), path)
    end
    write("pg.crv", "---\n---\nhello\n")
    write("_custom/data", "data")
    2.times { site("anonymous_path_spec" => true).process }
  end

  it "replays an earlier page hook that supplies a later layout" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["producer_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["producer_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["default"]
    end
    write("a.md", "---\n---\nproducer")
    write("b.crv", "---\nlayout: base\n---\nconsumer")
    write("_layouts/default.html", "<main>{{ content }}</main>")
    2.times { site("producer_spec" => true).process }
    expect(File.read(File.join(@out, "b.html"))).to include("<main>")
  end

  it "preserves plugin-owned static destinations" do
    custom = Class.new(Jekyll::StaticFile) do
      def destination(dest)
        File.join(dest, @destination)
      end
    end
    Jekyll::Hooks.register :site, :post_read do |current|
      next unless current.config["custom_destination_spec"]

      file = custom.new(current, current.source, "", "plain.txt")
      file.instance_variable_set(:@destination, "custom.txt")
      current.static_files << file
    end
    write("plain.txt", "plain")
    write("pg.crv", "---\n---\nhello")
    site("custom_destination_spec" => true).process
    expect(File.read(File.join(@out, "custom.txt"))).to eq("plain")
  end

  it "keeps the later writer after a forced hook moves another document" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["late_collision_spec"] && doc.basename == "a.crv"

      doc.data["permalink"] = "/hooked/"
    end
    write("_notes/a.crv", "---\nregenerate: true\n---\nfirst")
    write("_notes/z.crv", "---\npermalink: /hooked/\n---\nlast")
    3.times do
      site("late_collision_spec" => true).process
      expect(File.read(File.join(@out, "hooked/index.html"))).to include("last")
    end
  end

  it "persists plain reader patterns supplied after reading" do
    Jekyll::Hooks.register :site, :post_read do |current|
      current.exclude << Class.new(String).new("other.html") if current.config["filter_type_spec"]
    end
    write("pg.crv", "---\nlayout: default\n---\nhello")
    write("_layouts/default.html", "<main>{{ content }}</main>")
    2.times { site("filter_type_spec" => true).process }
  end

  it "invalidates consumers of incomplete hidden layout reports" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["hidden_parent_spec"]

      current.layouts["inner"].data["layout"] = [current.config["hidden_parent_spec"]]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["hidden_parent_spec"]

      page.site.regenerator.add_dependency(page.site.in_source_dir("pg.crv"), page.site.in_source_dir("_notes/n.crv"))
      page.content = page.site.layouts["inner"].data["layout"].first
    end
    write("pg.crv", "---\n---\nhello")
    write("_notes/n.crv", "---\nlayout: inner\n---\nhello")
    write("_layouts/inner.html", "{{ content }}")
    %w[one two].each do |parent|
      site("hidden_parent_spec" => parent, "collections" => { "notes" => { "output" => false } }).process
      expect(File.read(File.join(@out, "pg.html"))).to include(parent)
    end
  end
end
