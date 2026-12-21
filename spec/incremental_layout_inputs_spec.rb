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

  %w[conditional slice enumeration].each do |method|
    it "observes missing keys read through #{method}" do
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["prewrite_spec"] == method

        layouts = page.site.layouts
        case method
        when "conditional"
          layouts["preferred"] ||= layouts["fallback"]
          layouts["base"] = layouts["preferred"]
        when "slice"
          layouts["base"] = layouts.slice("preferred").values.first || layouts["fallback"]
        when "enumeration"
          page.data["layout"] = layouts.any? { |name, _| name == "preferred" } ? "preferred" : "fallback"
        end
      end
      write("pg.crv", "---\nlayout: base\n---\nhello")
      write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
      site("prewrite_spec" => method).process
      write("_layouts/preferred.html", "<main>{{ content }}</main>")
      site("prewrite_spec" => method).process
      expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
    end
  end

  it "distinguishes overlapping destination roots at one absolute output path" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.first.data["permalink"] = current.config["nested_dest_spec"] if current.config["nested_dest_spec"]
    end
    write("pg.crv", "---\n---\n{{ page.url }}")
    site("nested_dest_spec" => "/sub/pg.html").process
    site(File.join(@out, "sub"), "nested_dest_spec" => "/pg.html").process
    expect(File.read(File.join(@out, "sub/pg.html"))).to include("<p>/pg.html</p>")
  end

  it "replays suppliers when a registered file selects the layout" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["registered_supplier_spec"]

      current = page.site
      if page.name == "a.md"
        current.layouts["base"] = current.layouts["plain"]
      else
        input = current.in_source_dir("_choice")
        current.regenerator.add_dependency(current.in_source_dir(page.relative_path), input)
        page.data["layout"] = File.read(input)
      end
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\n---\nhello")
    %w[none base].each do |name|
      write("_choice", name)
      site("registered_supplier_spec" => true).process
    end
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "preserves the Liquid selection before the placement alias is replaced" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["liquid_override_spec"]

      layouts = page.site.layouts
      layouts["base"] = layouts[page.name == "a.md" ? "label" : "plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/label.html", "---\nlabel: original\n---\n{{ content }}")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\nlayout: base\n---\nhello {{ layout.label }}")
    site("liquid_override_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("original")
    site("liquid_override_spec" => true, "exclude" => ["a.md"]).process
    expect(File.read(File.join(@out, "z.html"))).not_to include("original")
  end

  %w[delete copy frozen merge].each do |method|
    it "observes layout selection through a #{method} operation" do
      Jekyll::Hooks.register :site, :pre_render do |current, _|
        current.layouts.freeze if current.config["observed_map_spec"] == "frozen"
      end
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["observed_map_spec"] == method

        layouts = page.site.layouts
        case method
        when "delete"
          layouts["base"] = layouts.delete("preferred") || layouts["fallback"]
        when "merge"
          layouts.merge!("preferred" => layouts["fallback"]) { |_, old, _| old }
          layouts["base"] = layouts["preferred"]
        when "copy"
          page.data["layout"] = layouts.dup.keys.include?("preferred") ? "preferred" : "fallback"
        when "frozen"
          page.data["layout"] = layouts.key?("preferred") ? "preferred" : "fallback"
        end
      end
      write("pg.crv", "---\nlayout: base\n---\nhello")
      write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
      site("observed_map_spec" => method).process
      write("_layouts/preferred.html", "<main>{{ content }}</main>")
      site("observed_map_spec" => method).process
      expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
    end
  end

  it "replays only the edited page among independent local aliases" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["independent_spec"]

      page.site.layouts["base"] = page.site.layouts[page.name.split(".").first]
    end
    10.times do |i|
      write("p#{i}.crv", "---\nlayout: base\n---\nhello")
      write("_layouts/p#{i}.html", "<main>{{ content }}</main>")
    end
    site("independent_spec" => true).process
    write("p0.crv", "---\nlayout: base\n---\nupdated")
    current = site("independent_spec" => true)
    current.process
    expect(current.pages.select(&:output).map(&:name)).to eq(["p0.crv"])
    entry = current.regenerator.metadata.fetch(current.in_source_dir("p0.crv"))
    record = entry.fetch("carve_outputs").values.first
    expect(Jekyll::Carve::OutputSnapshot.valid?(record.merge("renderer" => {}))).to be(false)
  end

  it "replays a fallback supplier after a layout disappears" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["lost_preferred_spec"]

      layouts = page.site.layouts
      layouts["fallback"] = layouts["plain"] if page.name == "a.md"
      page.data["layout"] = layouts.key?("preferred") ? "preferred" : "fallback" if page.name == "z.crv"
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/preferred.html", "<aside>{{ content }}</aside>")
    write("z.crv", "---\n---\nhello")
    site("lost_preferred_spec" => true).process
    site("lost_preferred_spec" => true, "exclude" => ["preferred.html"]).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "keeps chained suppliers separate across destinations" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["dest_alias_spec"]

      layouts = page.site.layouts
      layouts["middle"] = layouts["plain"] if page.name == "a.md"
      layouts["base"] = layouts[page.site.config["dest_alias_spec"]] if page.name == "b.md"
    end
    write("a.md", "---\n---\nproducer")
    write("b.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/other.html", "<aside>{{ content }}</aside>")
    write("z.crv", "---\nlayout: base\n---\nconsumer")
    site("dest_alias_spec" => "middle").process
    site("#{@out}2", "dest_alias_spec" => "other").process
    site("dest_alias_spec" => "middle").process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "discovers a locally consumed alias for a new page" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["new_consumer_spec"] && page.name == "a.crv"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("a.crv", "---\nlayout: base\n---\nproducer")
    site("new_consumer_spec" => true).process
    write("z.crv", "---\nlayout: base\n---\nconsumer")
    site("new_consumer_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "skips unrelated producers while restoring an alias" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["unrelated_spec"] && page.extname == ".md"

      page.site.layouts[page.name] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("b.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\nlayout: a.md\n---\nconsumer")
    site("unrelated_spec" => true).process
    current = site("unrelated_spec" => true)
    current.process
    expect(current.pages.find { |page| page.name == "b.md" }.output).to be_nil
  end

  it "distinguishes an explicit nil entry from a missing lookup on an opted-out page" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts["none"] = nil if current.config["nil_entry_spec"] == "second"
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["nil_entry_spec"]

      page.data["layout"] = "plain" if page.site.layouts.key?("none")
    end
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: none\n---\nhello")
    %w[first second].each { |step| site("nil_entry_spec" => step).process }
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "observes nil-keyed default parents" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts[nil] = current.layouts["plain"] if current.config["nil_parent_spec"]
    end
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/child.html", "{{ content }}")
    write("pg.crv", "---\nlayout: child\n---\nhello")
    site.process
    site("nil_parent_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "discovers a locally consumed alias for a new parent request" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["local_parent_spec"] && page.name == "a.crv"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/child.html", "---\nlayout: base\n---\n{{ content }}")
    write("a.crv", "---\nlayout: base\n---\nproducer")
    site("local_parent_spec" => true).process
    write("z.crv", "---\nlayout: child\n---\nconsumer")
    site("local_parent_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "records Liquid layout data even without an explicit request" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts[nil] = current.layouts["plain"] if current.config["nil_data_spec"]
    end
    write("_layouts/plain.html", "---\nlabel: new\n---\n{{ content }}")
    write("pg.crv", "---\n---\nhello {{ layout.label }}")
    site.process
    site("nil_data_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  %w[default proc false].each do |method|
    it "observes layout choices made through #{method}" do
      Jekyll::Hooks.register :site, :pre_render do |current, _|
        next unless current.config["typed_lookup_spec"] == method

        layouts = current.layouts
        layouts.default = layouts["preferred"] || layouts["fallback"] if method == "default"
        layouts["choice"] = layouts.key?("preferred") ? false : nil if method == "false"
      end
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["typed_lookup_spec"] == method

        layouts = page.site.layouts
        layouts["base"] = %w[preferred fallback].filter_map(&layouts).first if method == "proc"
        page.data["layout"] = layouts["choice"] == false ? "preferred" : "fallback" if method == "false"
      end
      write("pg.crv", "---\nlayout: base\n---\nhello")
      write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
      site("typed_lookup_spec" => method).process
      write("_layouts/preferred.html", "<main>{{ content }}</main>")
      site("typed_lookup_spec" => method).process
      expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
    end
  end

  it "replays skipped collection writers after site post-render moves" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["site_move_spec"]

      page = current.pages.first
      page.data["permalink"] = "/notes/b.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
    end
    write("a.crv", "---\nregenerate: true\n---\nfirst")
    write("_notes/b.crv", "---\n---\nlast")
    site.process
    3.times do
      site("site_move_spec" => true).process
      expect(File.read(File.join(@out, "notes/b.html"))).to include("last")
    end
  end

  it "handles switching incremental mode on a reused site" do
    write("pg.crv", "---\n---\nhello")
    current = site
    [true, false, true].each do |enabled|
      current.config["incremental"] = enabled
      current.process
      expect(File.read(File.join(@out, "pg.html"))).to include("hello")
    end
  end

  it "retains conditional producer reads even before the first assignment" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["conditional_producer_spec"] && page.name == "a.md"

      layouts = page.site.layouts
      layouts["base"] = layouts["preferred"] if layouts.key?("preferred")
    end
    write("a.md", "---\n---\nproducer")
    write("z.crv", "---\nlayout: base\n---\nconsumer")
    site("conditional_producer_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("conditional_producer_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "observes lookups on a separate renderer map" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.first.renderer.layouts = current.layouts.dup if current.config["renderer_lookup_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["renderer_lookup_spec"]

      page.data["layout"] = page.renderer.layouts.key?("preferred") ? "preferred" : "none"
    end
    write("pg.crv", "---\n---\nhello")
    site("renderer_lookup_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("renderer_lookup_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "restores a local supplier for a new hook-selected request" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["dynamic_local_spec"]

      page.site.layouts["base"] = page.site.layouts["plain"] if page.name == "a.crv"
      page.data["layout"] = "base" if page.name == "z.crv"
    end
    write("a.crv", "---\nlayout: base\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    site("dynamic_local_spec" => true).process
    write("z.crv", "---\n---\nconsumer")
    site("dynamic_local_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "keeps full-build permalink hooks ahead of destination checks" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/hooked/" if doc.site.config["full_permalink_spec"]
    end
    write("_notes/pg.crv", "---\n---\nhello")
    site("incremental" => false, "full_permalink_spec" => true).process
    expect(File.read(File.join(@out, "hooked/index.html"))).to include("hello")
  end

  it "renders the skipped writer itself after a post-render move" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["own_move_spec"]

      page = current.pages.first
      page.data["permalink"] = "/moved.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
    end
    write("pg.crv", "---\n---\nhello")
    site.process
    site("own_move_spec" => true).process
    expect(File.read(File.join(@out, "moved.html"))).to include("hello")
  end

  it "reconsiders a local supplier when a registered file changes" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["local_input_spec"]

      current = page.site
      if page.name == "a.crv"
        current.layouts["base"] = current.layouts["plain"]
      else
        input = current.in_source_dir("_choice")
        current.regenerator.add_dependency(current.in_source_dir(page.relative_path), input)
        page.data["layout"] = File.read(input)
      end
    end
    write("a.crv", "---\nlayout: base\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\n---\nhello")
    %w[none base].each do |name|
      write("_choice", name)
      site("local_input_spec" => true).process
    end
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  %w[enumeration object].each do |method|
    it "observes conditional suppliers using #{method} lookups" do
      token = Object.new
      Jekyll::Hooks.register :site, :pre_render do |current, _|
        next unless current.config["supplier_keys_spec"] == method && method == "object"

        current.layouts[token] = current.layouts["preferred"] if current.layouts.key?("preferred")
      end
      Jekyll::Hooks.register :pages, :pre_render do |page|
        next unless page.site.config["supplier_keys_spec"] == method && page.name == "a.md"

        layouts = page.site.layouts
        found = method == "object" ? layouts.key?(token) : layouts.keys.include?("preferred")
        layouts["base"] = layouts["preferred"] if found
      end
      write("a.md", "---\n---\nproducer")
      write("z.crv", "---\nlayout: base\n---\nhello")
      site("supplier_keys_spec" => method).process
      write("_layouts/preferred.html", "<main>{{ content }}</main>")
      site("supplier_keys_spec" => method).process
      expect(File.read(File.join(@out, "z.html"))).to include("<main>")
    end
  end

  it "applies site transformations once to output needed after a move" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["footer_move_spec"]

      page = current.pages.first
      page.data["permalink"] = "/moved.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
      page.output += "footer" if page.output
    end
    write("pg.crv", "---\n---\nhello")
    site.process
    site("footer_move_spec" => true).process
    expect(File.read(File.join(@out, "moved.html"))).to match(/hello.*footer\z/m)
  end

  it "rebuilds after a full pass changed the output on a reused site" do
    write("pg.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/base.html", "<main>{{ content }}</main>")
    current = site
    current.process
    current.config["incremental"] = false
    current.exclude << "base.html"
    current.process
    current.config["incremental"] = true
    current.exclude.delete("base.html")
    current.process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "rechecks static writers moved by site hooks" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["static_move_spec"]

      asset = current.static_files.find { |file| file.name == "asset.html" }
      asset.define_singleton_method(:destination) { |dest| File.join(dest, "pg.html") }
    end
    write("pg.crv", "---\nregenerate: true\n---\nhello")
    write("asset.html", "static")
    site.process
    site("static_move_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to eq("static")
  end

  it "keeps the later assignment of the same layout object" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["same_object_spec"] && page.extname == ".md"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    %w[a b].each { |name| write("#{name}.md", "---\n---\nproducer") }
    write("z.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    site("same_object_spec" => true).process
    site("same_object_spec" => true, "exclude" => ["a.md"]).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "restores a nil-keyed supplier for a new Liquid consumer" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["nil_supplier_spec"] && page.name == "a.md"

      page.site.layouts[nil] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "---\nlabel: shown\n---\n{{ content }}")
    site("nil_supplier_spec" => true).process
    write("z.crv", "---\n---\n{{ layout.label }}")
    site("nil_supplier_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("shown")
  end

  it "preserves replacement output without replaying ordinary inspections" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["inspect_spec"]

      current.pages.map(&:output)
      next unless current.config["inspect_spec"] == "replace"

      page = current.pages.first
      page.data["permalink"] = "/moved.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
      page.output = "replacement"
    end
    write("pg.crv", "---\n---\nhello")
    site.process
    current = site("inspect_spec" => "read")
    current.process
    expect(current.pages.first.output).to be_nil
    site("inspect_spec" => "replace").process
    expect(File.read(File.join(@out, "moved.html"))).to eq("replacement")
  end

  it "rechecks conditional assignments after an earlier page supplies the key" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["conditional_chain_spec"]

      layouts = page.site.layouts
      layouts["base"] = layouts["preferred"] if page.name == "a.md" && layouts.key?("preferred")
      layouts["base"] = layouts["override"] if page.name == "b.md" && layouts.key?("base")
    end
    %w[a b].each { |name| write("#{name}.md", "---\n---\nproducer") }
    write("z.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/override.html", "<main>{{ content }}</main>")
    site("conditional_chain_spec" => true).process
    write("_layouts/preferred.html", "<aside>{{ content }}</aside>")
    site("conditional_chain_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "checks a producer edit separately for each destination" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["supplier_version_spec"] && page.data["enabled"]

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("z.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "supplier_version_spec" => true).process }
    write("a.md", "---\nenabled: true\n---\nproducer")
    destinations.reverse_each do |dest|
      site(dest, "supplier_version_spec" => true).process
      expect(File.read(File.join(dest, "z.html"))).to include("<main>")
    end
  end

  it "allows a page hook to freeze the layout map during rendering" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.site.layouts.freeze if page.site.config["freeze_during_spec"]
    end
    %w[a b].each { |name| write("#{name}.crv", "---\n---\nhello") }
    site("freeze_during_spec" => true).process
    expect(File.read(File.join(@out, "b.html"))).to include("hello")
    expect(Jekyll::Carve::OutputSnapshot.valid_rules?([])).to be(false)
  end

  it "applies a site transformation to a skipped writer after another page moves" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["competing_footer_spec"]

      page = current.pages.first
      page.data["permalink"] = "/notes/b.html"
      page.instance_variable_set(:@url, nil)
      page.instance_variable_set(:@destination, nil)
      doc = current.collections["notes"].docs.first
      doc.output += "footer" if doc.output
    end
    write("a.crv", "---\nregenerate: true\n---\nfirst")
    write("_notes/b.crv", "---\n---\nlast")
    site.process
    site("competing_footer_spec" => true).process
    expect(File.read(File.join(@out, "notes/b.html"))).to match(/last.*footer\z/m)
  end

  it "replays before applying a newly registered site transformation" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["registered_footer_spec"]

      page = current.pages.first
      input = current.in_source_dir("_preferred")
      input = current.in_source_dir("_fallback") unless File.file?(input)
      current.regenerator.add_dependency(current.in_source_dir(page.relative_path), input)
      page.output += File.read(input) if page.output
    end
    write("pg.crv", "---\n---\nhello")
    write("_fallback", "old")
    site("registered_footer_spec" => true).process
    write("_preferred", "new")
    site("registered_footer_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to match(/hello.*new\z/m)
  end

  it "rechecks renderer-specific choices on a Markdown supplier" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.first.renderer.layouts = current.layouts.dup if current.config["producer_renderer_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["producer_renderer_spec"] && page.name == "a.md"

      map = page.renderer.layouts
      page.site.layouts["base"] = map["preferred"] if map.key?("preferred")
    end
    write("a.md", "---\n---\nproducer")
    write("z.crv", "---\nlayout: base\n---\nhello")
    site("producer_renderer_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("producer_renderer_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "detects order-only layout changes in nested data" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["ordered_data_spec"] && page.name == "a.md"

      items = page.site.layouts["base"].data["items"]
      items["first"] = items.delete("first")
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/base.html", "---\nitems: {first: 1, second: 2}\n---\n{{ content }}")
    2.times do |index|
      write("z.crv", "---\nlayout: base\n---\n#{index} {% for item in layout.items %}{{ item[0] }} {% endfor %}")
      site("ordered_data_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("second first")
    end
  end

  it "restores an earlier supplier when an override stops assigning" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["override_stop_spec"] && page.data["pick"]

      page.site.layouts["base"] = page.site.layouts[page.data["pick"]]
    end
    write("a.md", "---\npick: plain\n---\nproducer")
    write("b.md", "---\npick: fancy\n---\noverride")
    write("z.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/fancy.html", "<aside>{{ content }}</aside>")
    site("override_stop_spec" => true).process
    write("b.md", "---\n---\ndisabled")
    site("override_stop_spec" => true).process
    expect(File.read(File.join(@out, "z.html"))).to include("<main>")
  end

  it "propagates site registrations through intermediate files" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["indirect_footer_spec"]

      page = current.pages.first
      input = current.in_source_dir("_preferred")
      input = current.in_source_dir("_fallback") unless File.file?(input)
      middle = current.in_source_dir("_settings")
      current.regenerator.add_dependency(current.in_source_dir(page.relative_path), middle)
      current.regenerator.add_dependency(middle, input)
      page.output += File.read(input) if page.output
    end
    write("pg.crv", "---\n---\nhello")
    write("_settings", "config")
    write("_fallback", "old")
    site("indirect_footer_spec" => true).process
    write("_preferred", "new")
    site("indirect_footer_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to match(/hello.*new\z/m)
  end

  it "batches competing path checks when a plugin inspects skipped pages" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      current.pages.map(&:output) if current.config["batch_inspection_spec"]
    end
    50.times { |index| write("pg#{index}.crv", "---\n---\nhello") }
    site.process
    checks = 0
    allow_any_instance_of(Jekyll::Carve::OutputGraph).to receive(:final_destinations).and_wrap_original do |original|
      checks += 1
      original.call
    end
    site("batch_inspection_spec" => true).process
    expect(checks).to eq(2)
  end

  it "restores a static file after a late collection owner leaves" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["late_static_owner_spec"]

      doc = current.collections["notes"].docs.first
      doc.data["permalink"] = "/pg.html"
      doc.instance_variable_set(:@url, nil)
      doc.instance_variable_set(:@destination, nil)
    end
    write("pg.html", "static")
    site.process
    write("_notes/pg.crv", "---\n---\ncollection")
    site("late_static_owner_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("collection")
    site("exclude" => ["_notes"]).process
    expect(File.read(File.join(@out, "pg.html"))).to eq("static")
  end

  it "rechecks a fresh reader's missing fallback input" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["fresh_input_spec"]

      current = page.site
      original = current.exclude
      current.exclude = original - ["preferred.html"]
      fresh = Jekyll::LayoutReader.new(current).read
      current.exclude = original
      current.layouts["base"] = fresh["preferred"] || current.layouts["fallback"]
    end
    write("pg.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
    site("fresh_input_spec" => true, "exclude" => ["preferred.html"]).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("fresh_input_spec" => true, "exclude" => ["preferred.html"]).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "preserves the first transformation before a second late input changes" do
    Jekyll::Hooks.register :site, :post_render do |current, _|
      next unless current.config["two_inputs_spec"]

      page = current.pages.first
      footer = File.file?(current.in_source_dir("_new")) ? "_new" : "_old"
      ["_header", footer].each do |name|
        path = current.in_source_dir(name)
        current.regenerator.add_dependency(current.in_source_dir(page.relative_path), path)
        page.output += File.read(path) if page.output
      end
    end
    write("pg.crv", "---\n---\nhello")
    write("_header", "header")
    write("_old", "old")
    site("two_inputs_spec" => true).process
    write("_new", "new")
    site("two_inputs_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("headernew")
  end
end
