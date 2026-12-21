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

  it "propagates through a dependency already stale from a collision" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["collision_chain_spec"]

      a, b, c = %w[a.crv b.crv c.crv].map { |file| doc.site.in_source_dir("_notes", file) }
      doc.site.regenerator.add_dependency(a, b) if doc.path == a
      doc.site.regenerator.add_dependency(b, c) if doc.path == b
      doc.content = doc.site.layouts.key?("late") ? "new" : "old"
    end
    write("_notes/a.crv", "---\n---\nblank")
    write("_notes/b.crv", "---\npermalink: /collision/\n---\nhello")
    write("_notes/c.crv", "---\nlayout: late\n---\nhello")
    write("other.md", "---\npermalink: /collision/\n---\nother")
    site("collision_chain_spec" => true).process
    write("_layouts/late.html", "<aside>{{ content }}</aside>")
    site("collision_chain_spec" => true).process
    expect(File.read(File.join(@out, "notes/a.html"))).to include("new")
  end

  it "observes new edges through a skipped writer in both destinations" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["added_edge_spec"] && page.data["take"]

      a, b, data = %w[a.crv b.crv _data_file].map { |file| page.site.in_source_dir(file) }
      page.site.regenerator.add_dependency(a, b)
      page.site.regenerator.add_dependency(b, data)
      page.content = File.read(data)
    end
    write("a.crv", "---\n---\nblank")
    write("b.crv", "---\n---\nhello")
    write("_data_file", "old")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest, "added_edge_spec" => true).process }
    write("a.crv", "---\ntake: true\n---\ntext")
    destinations.each { |dest| site(dest, "added_edge_spec" => true).process }
    write("_data_file", "new")
    destinations.reverse_each do |dest|
      site(dest, "added_edge_spec" => true).process
      expect(File.read(File.join(dest, "a.html"))).to include("new")
    end
  end

  it "restores a static writer after a Carve page temporarily owns the path" do
    write("pg.crv", "---\n---\ncarved")
    write("pg.html", "static")
    site.process
    site("exclude" => ["pg.html"]).process
    site("exclude" => ["pg.crv"]).process
    expect(File.read(File.join(@out, "pg.html"))).to eq("static")
  end

  it "rechecks the collection root for relative Liquid includes" do
    write("pg.crv", "---\ncollection: news\n---\n{% include_relative header.html %}")
    write("one/header.html", "old")
    write("two/header.html", "new")
    %w[one two].each { |root| site("collections_dir" => root).process }
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "retires a producer once its consumer leaves the build" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["retired_spec"] && page.data["maker"]

      page.site.layouts["base"] = page.site.layouts["default"]
    end
    write("a.md", "---\nmaker: true\n---\nmaker")
    write("b.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/default.html", "{{ content }}")
    site("retired_spec" => true).process
    write("a.md", "---\n---\nplain")
    site("retired_spec" => true, "exclude" => ["b.crv"]).process
    output = File.join(@out, "a.html")
    File.utime(1, 1, output)
    site("retired_spec" => true, "exclude" => ["b.crv"]).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "rejects a partial Liquid resolution record" do
    write("pg.crv", "---\n---\n{% include header.html %}")
    write("_includes/header.html", "hello")
    site.process
    current = site
    output = File.join(@out, "pg.html")
    entry = current.regenerator.metadata.fetch(current.in_source_dir("pg.crv"))
    entry.fetch("carve_outputs").fetch(output)["resolutions"]["header.html"] = "partial"
    File.write(output, "stale")
    current.process
    expect(File.read(output)).to include("hello")
  end

  it "checks dependent layouts after earlier hooks restore their aliases" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["restored_alias_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["restored_alias_spec"]

      current = page.site
      current.layouts["base"] = current.layouts["default"] if page.name == "a.md"
      current.regenerator.add_dependency(current.in_source_dir("c.crv"), current.in_source_dir("b.crv")) if page.name == "c.crv"
    end
    write("a.md", "---\n---\nmaker")
    write("b.crv", "---\nlayout: base\n---\nhello")
    write("c.crv", "---\n---\nconsumer")
    write("_layouts/default.html", "{{ content }}")
    site("restored_alias_spec" => true).process
    output = File.join(@out, "c.html")
    File.utime(1, 1, output)
    site("restored_alias_spec" => true).process
    expect(File.mtime(output)).to eq(Time.at(1))
  end

  it "keeps local alias overrides independent of earlier pages" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["local_alias_spec"]

      page.site.layouts["base"] = page.site.layouts[page.data["pick"]]
    end
    100.times do |index|
      write("#{index}.crv", "---\nlayout: base\npick: opt#{index % 2}\n---\nhello")
    end
    2.times { |index| write("_layouts/opt#{index}.html", "<hr>{{ content }}") }
    site("local_alias_spec" => true).process
    current = site("local_alias_spec" => true)
    current.process
    count = current.regenerator.metadata.values.sum do |entry|
      entry.fetch("carve_outputs", {}).values.sum { |snapshot| snapshot["producers"].size }
    end
    expect(count).to eq(0)
    expect(current.pages.count(&:output)).to eq(0)
  end

  it "isolates URL placeholders already accessed on a collection document" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.collections["notes"].docs.first.url_placeholders if current.config["placeholder_spec"]
    end
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      doc.data["permalink"] = "/hooked.xml" if doc.site.config["placeholder_spec"]
    end
    write("_notes/pg.crv", "---\nregenerate: true\n---\nhello")
    site("placeholder_spec" => true).process
    expect(File).to exist(File.join(@out, "hooked.xml"))
  end

  it "distinguishes original reader filters from post-read settings" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :post_read do |current|
      current.exclude = current.exclude - ["*.html"] if current.config["post_filter_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.renderer.layouts = Jekyll::LayoutReader.new(page.site).read if page.site.config["post_filter_spec"]
    end
    write("pg.crv", "---\nlayout: default\n---\nhello")
    site("post_filter_spec" => true, "exclude" => ["*.html"]).process
    write("_layouts/default.html", "<main>{{ content }}</main>")
    site("post_filter_spec" => true, "exclude" => ["*.html"]).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "refreshes a relative include after the page path changes" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.first.data["path"] = current.config["path_base_spec"] if current.config["path_base_spec"]
    end
    write("pg.crv", "---\n---\n{% include_relative part.html %}")
    write("one/part.html", "old")
    write("two/part.html", "new")
    %w[one two].each { |dir| site("path_base_spec" => "#{dir}/pg.crv").process }
    expect(File.read(File.join(@out, "pg.html"))).to include("new")
  end

  it "replays in-place data producers only while their current output needs them" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["in_place_spec"] && page.name == "a.md"

      page.site.layouts["base"].data["notice"] = "shown"
    end
    write("a.md", "---\n---\nmaker")
    write("_layouts/base.html", "{{ content }}")
    2.times do |index|
      write("z.crv", "---\nlayout: base\n---\n#{index} {{ layout.notice }}")
      site("in_place_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("shown")
    end
    write("z.crv", "---\npermalink: /moved/\n---\nplain")
    site("in_place_spec" => true).process
    current = site("in_place_spec" => true)
    current.process
    expect(current.pages.find { |page| page.name == "a.md" }.output).to be_nil
  end

  it "rebuilds a malformed output map" do
    write("pg.crv", "---\n---\nhello")
    site.process
    current = site
    current.regenerator.metadata.fetch(current.in_source_dir("pg.crv"))["carve_outputs"] = []
    current.process
    expect(current.pages.first.output).to include("hello")
  end

  it "keeps aliases read with dig through a forced producer" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.pages.sort_by!(&:name) if current.config["forced_chain_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["forced_chain_spec"]

      layouts = page.site.layouts
      layouts["middle"] = layouts["plain"] if page.name == "a.md"
      layouts["base"] = layouts.dig("middle") if page.name == "b.md"
    end
    write("a.md", "---\n---\nproducer")
    write("b.md", "---\nregenerate: true\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("z.crv", "---\nlayout: base\n---\nconsumer")
    2.times do
      site("forced_chain_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include("<main>")
    end
  end

  it "refreshes an unchanged consumer when its producer changes layout data" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["notice_spec"] && page.name == "a.md"

      page.site.layouts["base"].data["notice"] = page.data["note"]
    end
    write("_layouts/base.html", "{{ content }}")
    write("z.crv", "---\nlayout: base\n---\n{{ layout.notice }}")
    %w[red blue].each do |color|
      write("a.md", "---\nnote: #{color}\n---\nproducer")
      site("notice_spec" => true).process
      expect(File.read(File.join(@out, "z.html"))).to include(color)
    end
  end

  it "remembers a missing preferred alias when a fallback was used" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["preferred_spec"]

      layouts = page.site.layouts
      layouts["base"] = layouts["preferred"] || layouts["fallback"]
    end
    write("pg.crv", "---\nlayout: base\n---\nhello")
    write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
    site("preferred_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("preferred_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "rechecks relative includes when safe mode is enabled" do
    write("dir/pg.crv", "---\n---\n{% include_relative part.html %}")
    write("_store/part.html", "outside")
    File.symlink("../_store/part.html", File.join(@source, "dir/part.html"))
    site("safe" => false).process
    expect { site("safe" => true).process }.to raise_error(IOError)
  end

  it "recovers from an invalid unwritten output map" do
    write("_notes/pg.crv", "---\n---\nhello")
    opts = { "collections" => { "notes" => { "output" => false } } }
    site(**opts).process
    current = site(**opts)
    current.regenerator.metadata.fetch(current.in_source_dir("_notes/pg.crv"))["carve_unwritten"] = []
    expect { current.process }.not_to raise_error
  end

  it "rechecks missing hook lookups when only the requested layout changes" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["preferred_name_spec"]

      page.data["layout"] = page.site.layouts.key?("preferred") ? "preferred" : "fallback"
    end
    write("pg.crv", "---\n---\nhello")
    write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
    site("preferred_name_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("preferred_name_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "replays an alias producer for a newly requested layout" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["new_alias_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\n---\nhello")
    site("new_alias_spec" => true).process
    write("pg.crv", "---\nlayout: base\n---\nhello")
    site("new_alias_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "retries a layout whose plugin data cannot be fingerprinted" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["opaque_spec"]

      current.layouts["base"].data.merge!("callback" => proc {}, "message" => current.config["opaque_spec"])
    end
    write("_layouts/base.html", "{{ content }}")
    write("pg.crv", "---\nlayout: base\n---\n{{ layout.message }}")
    %w[one two].each do |message|
      site("opaque_spec" => message).process
      expect(File.read(File.join(@out, "pg.html"))).to include(message)
    end
  end

  it "freezes the pre-hook selection for an in-place page mutation" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.site.layouts["base"].data["notice"] = "shown" if page.site.config["local_notice_spec"]
    end
    write("_layouts/base.html", "{{ content }}")
    write("pg.crv", "---\nlayout: base\n---\nhello")
    site("local_notice_spec" => true).process
    current = site("local_notice_spec" => true)
    current.process
    expect(current.pages.first.output).to be_nil
  end

  it "fingerprints unchanged layouts once per build" do
    100.times do |index|
      write("_layouts/base#{index}.html", "{{ content }}")
      write("page#{index}.crv", "---\nlayout: base0\n---\nhello")
    end
    expect(Jekyll::Carve::LayoutSelection).to receive(:state).exactly(100).times.and_call_original
    site.process
  end

  it "rejects a false output map" do
    write("pg.crv", "---\n---\nhello")
    site.process
    current = site
    current.regenerator.metadata.fetch(current.in_source_dir("pg.crv"))["carve_outputs"] = false
    current.process
    expect(current.pages.first.output).to include("hello")
  end

  it "replays an earlier skipped consumer after a late permalink move" do
    Jekyll::Hooks.register :documents, :pre_render do |doc|
      next unless doc.site.config["late_consumer_spec"]

      if doc.basename == "a.crv"
        doc.site.regenerator.add_dependency(doc.path, doc.site.in_source_dir("_notes/z.crv"))
        doc.content = doc.site.config["late_consumer_spec"]
      elsif doc.site.config["late_consumer_spec"] == "moved"
        doc.data["permalink"] = "/moved/"
      end
    end
    write("_notes/a.crv", "---\n---\ntext")
    write("_notes/z.crv", "---\nregenerate: true\n---\ntext")
    %w[original moved].each do |target|
      site("late_consumer_spec" => target).process
      expect(File.read(File.join(@out, "notes/a.html"))).to include(target)
    end
  end

  it "discovers a supplier when a layout gains a new parent" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["parent_supplier_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/child.html", "{{ content }}")
    write("pg.crv", "---\nlayout: child\n---\nhello")
    site("parent_supplier_spec" => true).process
    write("_layouts/child.html", "---\nlayout: base\n---\n{{ content }}")
    site("parent_supplier_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "refreshes a kept output when its upstream advanced while it was excluded" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["absent_spec"] && page.name == "a.crv"

      current = page.site
      current.regenerator.add_dependency(current.in_source_dir("a.crv"), current.in_source_dir("b.crv"))
      page.content = File.read(current.in_source_dir("_includes/frag.crv"))
    end
    write("a.crv", "---\n---\nhello")
    write("b.crv", "---\nrender_with_liquid: false\n---\n{{ _includes/frag.crv }}")
    write("_includes/frag.crv", "old")
    site("absent_spec" => true).process
    write("_includes/frag.crv", "new")
    site("absent_spec" => true, "exclude" => ["a.crv"], "keep_files" => ["a.html"]).process
    site("absent_spec" => true).process
    expect(File.read(File.join(@out, "a.html"))).to include("new")
  end

  it "observes lookups on a replacement hash when placement is disabled" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts = current.layouts.transform_values(&:itself) if current.config["disabled_lookup_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["disabled_lookup_spec"]

      page.data["layout"] = page.site.layouts.key?("preferred") ? "preferred" : "none"
    end
    write("pg.crv", "---\n---\nhello")
    site("disabled_lookup_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    site("disabled_lookup_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "checks upstream coverage and scans the original layout map once" do
    10.times do |index|
      write("_layouts/base#{index}.html", "{{ content }}")
      write("page#{index}.crv", "---\nlayout: base0\n---\nhello")
    end
    current = site
    expect(current).to receive(:carve_layout_signature).once.and_call_original
    current.process
    entry = current.regenerator.metadata.fetch(current.in_source_dir("page0.crv"))
    record = entry.fetch("carve_outputs").values.first
    expect(Jekyll::Carve::OutputSnapshot.valid?(record.merge("upstream" => { 23 => nil }))).to be(false)
  end

  it "retires the old snapshot while keeping the file after a move" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      next unless current.config["retained_move_spec"]

      current.pages.first.data["permalink"] = current.config["retained_move_spec"]
    end
    write("pg.crv", "---\n---\nhello")
    site("retained_move_spec" => "/old.html").process
    current = site("retained_move_spec" => "/new.html", "keep_files" => ["old.html"])
    current.process
    expect(File).to exist(File.join(@out, "old.html"))
    entry = current.regenerator.metadata.fetch(current.in_source_dir("pg.crv"))
    expect(entry.fetch("carve_outputs").keys).to eq([File.join(@out, "new.html")])
  end

  it "distinguishes fresh reader results with matching filters" do
    skip "requires Page#renderer" unless Jekyll::Page.method_defined?(:renderer)

    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts = current.layouts.reject { |name, _| name == "base" } if current.config["same_filter_spec"]
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      page.renderer.layouts = Jekyll::LayoutReader.new(page.site).read if page.site.config["same_filter_spec"]
    end
    write("pg.crv", "---\nlayout: base\n---\nhello")
    site("same_filter_spec" => true).process
    write("_layouts/base.html", "<main>{{ content }}</main>")
    site("same_filter_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "replays store assignments for newly hook-selected layouts and changed suppliers" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["store_spec"]

      layouts = page.site.layouts
      layouts.store("base", layouts[page.data["pick"]]) if page.name == "a.md"
      page.data["layout"] = "base" if page.data["choose"]
    end
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("_layouts/fancy.html", "<aside>{{ content }}</aside>")
    write("a.md", "---\npick: plain\n---\nproducer")
    write("pg.crv", "---\n---\nhello")
    site("store_spec" => true).process
    write("pg.crv", "---\nchoose: true\n---\nhello")
    site("store_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
    write("a.md", "---\npick: fancy\n---\nproducer")
    site("store_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<aside>")
  end

  it "preserves false as a hook lookup key" do
    Jekyll::Hooks.register :site, :pre_render do |current, _|
      current.layouts[false] = current.layouts["preferred"] if current.config["false_key_spec"] == "second"
    end
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["false_key_spec"]

      layouts = page.site.layouts
      layouts["base"] = layouts[false] || layouts["fallback"]
    end
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    write("_layouts/fallback.html", "<aside>{{ content }}</aside>")
    write("pg.crv", "---\nlayout: base\n---\nhello")
    %w[first second].each { |step| site("false_key_spec" => step).process }
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "replays a supplier when a missing child appears with a parent" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["missing_child_spec"] && page.name == "a.md"

      page.site.layouts["base"] = page.site.layouts["plain"]
    end
    write("a.md", "---\n---\nproducer")
    write("_layouts/plain.html", "<main>{{ content }}</main>")
    write("pg.crv", "---\nlayout: child\n---\nhello")
    site("missing_child_spec" => true).process
    write("_layouts/child.html", "---\nlayout: base\n---\n{{ content }}")
    site("missing_child_spec" => true).process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
  end

  it "keeps the registering consumer's edges when a forced intermediary rerenders" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["forced_edge_spec"] && page.name == "a.crv"

      a, b, data = %w[a.crv b.crv _data_file].map { |file| page.site.in_source_dir(file) }
      page.site.regenerator.add_dependency(a, b)
      page.site.regenerator.add_dependency(b, data)
      page.content = File.read(data)
    end
    write("a.crv", "---\n---\nblank")
    write("b.crv", "---\nregenerate: true\n---\nhello")
    write("_data_file", "old")
    destinations = [@out, "#{@out}2"]
    2.times { destinations.each { |dest| site(dest, "forced_edge_spec" => true).process } }
    write("_data_file", "new")
    destinations.each do |dest|
      site(dest, "forced_edge_spec" => true).process
      expect(File.read(File.join(dest, "a.html"))).to include("new")
    end
  end

  it "observes layout enumeration and rejects malformed filter metadata" do
    Jekyll::Hooks.register :pages, :pre_render do |page|
      next unless page.site.config["enum_spec"]

      page.data["layout"] = page.site.layouts.keys.include?("preferred") ? "preferred" : "none"
    end
    write("pg.crv", "---\n---\nhello")
    site("enum_spec" => true).process
    write("_layouts/preferred.html", "<main>{{ content }}</main>")
    current = site("enum_spec" => true)
    current.process
    expect(File.read(File.join(@out, "pg.html"))).to include("<main>")
    entry = current.regenerator.metadata.fetch(current.in_source_dir("pg.crv"))
    record = entry.fetch("carve_outputs").values.first
    expect(Jekyll::Carve::OutputSnapshot.valid?(record.merge("filter" => false))).to be(false)
  end
end
