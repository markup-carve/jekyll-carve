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
end
