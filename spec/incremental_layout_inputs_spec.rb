# frozen_string_literal: true

require_relative "incremental_output_site"

RSpec.describe "Incremental layout inputs" do
  include_context "incremental output site"

  it "replays in-place mutations through a different alias" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts["base"] = current.layouts["plain"] if current.config["identity_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["identity_spec"] && page.name == "a.md"

      page.site.layouts["plain"].data["label"] = "changed"
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "{{ content }}")
    write("z.crv", "---\nlayout: base\n---\n{{ layout.label }}")
    2.times do
      site("identity_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("changed")
    end
  end

  it "replays a supplier for a parent introduced in memory" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts["child"].data["layout"] = "base" if current.config["memory_parent_spec"] == "second"
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["memory_parent_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/child.html", "{{ content }}")
    write("z.crv", "---\nlayout: child\n---\nhello")
    %w[first second].each { |step| site("memory_parent_spec" => step).process }
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "observes filtering before local alias writes and validates registrations" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["filtered_keys_spec"]

      layouts = page.site.layouts
      preferred = layouts.select { |name, _| name == "preferred" }
      layouts["base"] = preferred.values.first || layouts["fallback"]
    end
    write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
    write("pg.crv", "---\nlayout: base\n---\nhello")
    site("filtered_keys_spec" => true).process
    current = site("filtered_keys_spec" => true)
    current.process
    expect(current.pages.first.output).to be_nil
    record = current.regenerator.metadata.fetch(current.in_source_dir("pg.crv")).fetch("carve_outputs").values.first
    expect(Jekyll::Carve::OutputSnapshot.valid?(record.merge("registrations" => {}))).to be(false)
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("filtered_keys_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end
end
