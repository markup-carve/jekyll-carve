# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Incremental hook observations" do
  include_context "incremental output site"

  it "leaves regenerated document URLs open to site hooks" do
    Jekyll::Hooks.register :site, :post_render, priority: :high do |current|
      next unless current.config["late_doc_url"]

      current.collections["notes"].docs.first.data["permalink"] = "/new/"
    end
    write("_notes/pg.crv", "---\nregenerate: true\n---\nhello")
    site("late_doc_url" => true).process
    expect(File.read(File.join(@out, "new/index.html"))).to include("hello")
  end

  it "keeps the static writer last when a Markdown page moves" do
    Jekyll::Hooks.register :site, :post_render do |current|
      next unless current.config["static_move_spec"]

      page = current.pages.find { |item| item.name == "a.md" }
      page.data["permalink"] = "/pg.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
    end
    write("a.md", "---\n---\nsource")
    write("other.crv", "---\n---\nother")
    write("pg.html", "static")
    site.process
    site("static_move_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to eq("static")
  end

  %i[merge! update].each do |method|
    it "replays competitors before output reads after #{method}" do
      Jekyll::Hooks.register :site, :post_render do |current|
        next unless current.config["bulk_move_spec"] == method.to_s

        page = current.pages.first
        doc = current.collections["notes"].docs.first
        doc.output
        page.data.public_send(method, "permalink" => "/notes/b.html")
        page.instance_variable_set(:@url, nil)
        page.instance_variable_set(:@destination, nil)
        doc.output += "footer" if doc.output
      end
      write("a.crv", "---\nregenerate: true\n---\nhello")
      write("_notes/b.crv", "---\n---\nlast")
      site.process
      site("bulk_move_spec" => method.to_s).process
      expect(File.read(File.join(@out, "notes/b.html"))).to include("last</p>footer")
    end
  end

  it "skips unchanged pages selecting a layout from a fresh reader" do
    renders = 0
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["fresh_select_spec"]

      renders += 1
      page.site.layouts["base"] = Jekyll::LayoutReader.new(page.site).read["alpha"]
    end
    write("pg.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/alpha.html", "<aside>{{ content }}</aside>")
    3.times { site("fresh_select_spec" => true).process }
    expect(renders).to eq(1)
  end
end
