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
end
