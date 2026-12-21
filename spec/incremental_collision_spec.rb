# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Late incremental render decisions" do
  include_context "incremental output site"

  it "renders a skipped collection writer when a page moves to its destination" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.site.pages.first.data["permalink"] = "/hooked/" if doc.site.config["late_page_spec"] && doc.data["regenerate"]
    end
    write("_notes/a.md", "---\npermalink: /hooked/\n---\n**last**")
    write("_notes/z.crv", "---\nregenerate: true\n---\ntrigger")
    write("a.crv", "---\nregenerate: true\n---\nfirst")
    2.times do
      site("late_page_spec" => true).process
      expect(File.read(File.join(@out, "hooked/index.html"))).to include("<strong>last</strong>")
    end
  end

  it "observes layouts first made eligible by a later renderer reader" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["later_renderer_spec"]

      page.site.exclude = page.site.exclude - ["*.html"]
      page.renderer.layouts = Jekyll::LayoutReader.new(page.site).read
    end
    write("pg.crv", "---\nlayout: default\n---\nhello")
    opts = { "later_renderer_spec" => true, "exclude" => ["*.html"] }
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, **opts).process }
    write("_layouts/default.html", "<main>{{ content }}</main>")
    destinations.reverse_each do |dest|
      site(dest, **opts).process
      expect(File.read(File.join(dest, "pg.html"))).to include("<main>")
    end
  end

  %w[none base].each do |name|
    it "retains the #{name} layout producer after a source edit" do
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["producer_edit_spec"] == name && page.name == "a.md"

        page.site.layouts[name] = page.site.layouts["labels"]
      end
      write("_layouts/labels.html", "---\nlabel: fromlayout\n---\n<main>{{ content }}</main>")
      write("a.md", "---\n---\nmaker")
      write("z.crv", "---\nlayout: #{name}\n---\nconsumer {{ layout.label }}")
      3.times do |index|
        write("a.md", "---\n---\nupdated maker") if index == 1
        site("producer_edit_spec" => name).process
        expect(File.read(File.join(@out, "z.html"))).to include(name == "none" ? "fromlayout" : "<main>")
      end
    end
  end

  it "detects a hook changing an integer parent to a float key" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["typed_producer_spec"]

      current.layouts[1] = current.layouts["one"]
      current.layouts[1.0] = current.layouts["float"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["typed_producer_spec"] && page.name == "a.md"

      page.site.layouts["child"].data["layout"] = 1.0
    end
    write("_layouts/one.html", "<int>{{ content }}</int>")
    write("_layouts/float.html", "<float>{{ content }}</float>")
    write("_layouts/child.html", "---\nlayout: 1\n---\n{{ content }}")
    write("a.md", "---\n---\nmaker")
    write("z.crv", "---\nlayout: child\n---\nconsumer")
    2.times do
      site("typed_producer_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("<float>")
    end
  end

  it "does not build layout signatures for skipped writers" do
    write("pg.md", "---\n---\nhello")
    site.process
    current = site
    expect(current).not_to receive(:carve_layout_signature)
    current.process
  end

  it "replays a skipped Carve collection writer after a late page move" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["late_carve_spec"] && doc.data["regenerate"]

      doc.site.pages.first.data["permalink"] = "/hooked/"
    end
    write("_notes/a.crv", "---\npermalink: /hooked/\n---\nlast")
    write("_notes/z.md", "---\nregenerate: true\n---\ntrigger")
    write("later.crv", "---\nregenerate: true\n---\nfirst")
    2.times do
      site("late_carve_spec" => true).process
      expect(File.read(File.join(@out, "hooked/index.html"))).to include("last")
    end
  end

  it "honors collection order when a Markdown hook moves onto a Carve output" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/hooked/" if doc.site.config["moving_md_spec"] && doc.basename == "a.md"
    end
    write("_notes/a.md", "---\nregenerate: true\n---\nfirst")
    write("_notes/z.crv", "---\npermalink: /hooked/\n---\nlast")
    2.times do
      site("moving_md_spec" => true).process
      expect(File.read(File.join(@out, "hooked/index.html"))).to include("last")
    end
  end

  it "replays prerequisite layout aliases" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["chained_alias_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["chained_alias_spec"]

      layouts = page.site.layouts
      layouts["middle"] = layouts["plain"] if page.name == "a.md"
      layouts["base"] = layouts["middle"] if page.name == "b.md"
    end
    write("a.md", "---\n---\nproducer")
    write("b.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\nlayout: base\n---\nconsumer")
    2.times do
      site("chained_alias_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("<main>")
    end
  end

  it "keeps a document subclass renderer independent from the destination probe" do
    skip "requires Document#renderer" unless Jekyll::Document.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["probe_subclass_spec"]

      docs = current.collections["notes"].docs
      old = docs.pop
      doc = Class.new(Jekyll::Document).new(old.path, site: current, collection: old.collection)
      doc.read
      doc.renderer.layouts = current.layouts
      docs << doc
    end
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/custom.xml" if doc.site.config["probe_subclass_spec"]
    end
    write("_notes/pg.crv", "---\nregenerate: true\n---\nhello")
    site("probe_subclass_spec" => true).process
    expect(File).to exist(File.join(@out, "custom.xml"))
  end

  it "checks Liquid include eligibility when safe mode changes" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.includes_load_paths << current.in_source_dir("_theme") if current.config["safe_priority_spec"]
    end
    write("pg.crv", "---\n---\n{% include header.html %}")
    write("_theme/header.html", "old")
    write("_store/new.html", "new")
    FileUtils.mkdir_p(File.join(@source, "_includes"))
    File.symlink("../_store/new.html", File.join(@source, "_includes/header.html"))
    site("safe" => true, "safe_priority_spec" => true).process
    site("safe" => false, "safe_priority_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "regenerates when persisted layout selections are incomplete" do
    write("pg.crv", "---\n---\nhello")
    site.process
    current = site
    output = File.join(@out, "pg.html")
    current.regenerator.metadata.fetch(current.in_source_dir("pg.crv")).fetch("carve_outputs").fetch(output).delete("renderer")
    File.write(output, "stale")
    current.process
    expect(File.read(output)).to include("hello")
  end
end
