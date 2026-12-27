# frozen_string_literal: true

require_relative "incremental_output_site"

# Jekyll renders an excerpt without hooks, in the middle of whichever page
# shows it, so these run a real `Jekyll::Site#process`.
RSpec.describe "Carve excerpts in a site build" do
  include_context "incremental output site"

  let(:warnings) { [] }

  before do
    allow(Jekyll.logger).to receive(:warn) { |topic, message| warnings << "#{topic} #{message}" }
    write("index.html", "---\n---\n{{ site.posts.first.excerpt }}")
  end

  def post(body)
    write("_posts/2026-01-01-post.crv", "---\nrender_with_liquid: false\n---\n#{body}")
  end

  def build(carve, **options)
    site(@out, "carve" => carve, "incremental" => false, **options).process
  end

  def output(path)
    File.read(File.join(@out, path))
  end

  describe "includes" do
    let(:carve) { { "includes" => true } }

    it "resolve against the post, not the page showing the excerpt" do
      write("frag.crv", "root fragment\n")
      write("_posts/frag.crv", "post fragment\n")
      post("{{ frag.crv }}\n\nMore.\n")
      build(carve)
      expect(output("index.html")).to include("post fragment")
      expect(output("index.html")).not_to include("root fragment")
    end

    it "may climb out of the post's directory inside the root" do
      write("_includes/frag.crv", "shared fragment\n")
      post("{{ ../_includes/frag.crv }}\n\nMore.\n")
      build(carve)
      expect(output("index.html")).to include("shared fragment")
      expect(warnings.grep(/include-/)).to be_empty
    end

    it "report a missing file once, against the post" do
      post("{{ nope.crv }}\n\nMore.\n")
      build(carve)
      expect(warnings.grep(/include-not-found/)).to match([a_string_including("_posts/2026-01-01-post.crv")])
    end

    it "resolve a page excerpt against its own page" do
      write("sub/frag.crv", "page fragment\n")
      write("sub/page.crv", "---\ntitle: Sub\nrender_with_liquid: false\n---\n{{ frag.crv }}\n\nMore.\n")
      write("index.html", "---\n---\nHome")
      write("_notes/list.html", "---\n---\n{% assign sub = site.pages | where: 'title', 'Sub' | first %}{{ sub.excerpt }}")
      build(carve, "page_excerpts" => true)
      expect(output("notes/list.html")).to include("page fragment")
    end

    it "leave the page showing the excerpt with its own includes" do
      write("_posts/frag.crv", "post fragment\n")
      write("sub/frag.crv", "sub fragment\n")
      post("{{ frag.crv }}\n\nMore.\n")
      write("sub/list.crv", "---\n---\n{{ site.posts.first.content | size }}\n\n{{ site.posts.first.excerpt | strip_html }}\n\n" \
                            "{% raw %}{{ frag.crv }}{% endraw %}\n")
      build(carve)
      expect(output("sub/list.html")).to include("post fragment").and include("sub fragment")
    end

    it "rebuild every page showing the excerpt when the fragment changes" do
      write("_posts/frag.crv", "first text\n")
      write("second.html", "---\n---\n{{ site.posts.first.excerpt }}")
      post("{{ frag.crv }}\n\nMore.\n")
      build(carve, "incremental" => true)
      write("_posts/frag.crv", "second text\n")
      build(carve, "incremental" => true)
      expect([output("index.html"), output("second.html")]).to all(include("second text"))
    end

    context "with a fragment edited during a build" do
      # Edit the fragment once, just before the page registers what it read.
      def edit_before(page)
        jekyll = site(@out, "carve" => carve)
        edited = false
        allow(jekyll.regenerator).to receive(:add_dependency).and_wrap_original do |original, path, *rest|
          write("_posts/frag.crv", "second text\n") if path.end_with?(page) && !edited
          edited ||= path.end_with?(page)
          original.call(path, *rest)
        end
        jekyll
      end

      before do
        write("_posts/frag.crv", "first text\n")
        write("second.html", "---\n---\n{{ site.posts.last.excerpt }}")
        post("{{ frag.crv }}\n\nMore.\n")
      end

      it "rebuild every page showing the excerpt" do
        edit_before("second.html").process
        build(carve, "incremental" => true)
        expect([output("index.html"), output("second.html")]).to all(include("second text"))
      end

      it "rebuild a page that alone was rendered again" do
        build(carve, "incremental" => true)
        write("index.html", "---\n---\nNew. {{ site.posts.first.excerpt }}")
        edit_before("index.html").process
        expect(output("index.html")).to include("New.").and include("first text")
        build(carve, "incremental" => true)
        expect(output("index.html")).to include("second text")
      end

      it "rebuild the pages when a plugin rendered the excerpt before" do
        jekyll = edit_before("index.html")
        allow(jekyll).to receive(:render).and_wrap_original do |original|
          jekyll.posts.docs.first.data["excerpt"].output
          original.call
        end
        jekyll.process
        build(carve, "incremental" => true)
        expect([output("index.html"), output("second.html")]).to all(include("second text"))
      end

      it "rebuild the pages when another excerpt shows the excerpt" do
        write("_posts/2026-01-02-outer.crv", "---\n---\n{{ site.posts.last.excerpt | strip_html }}\n\nMore.\n")
        edit_before("second.html").process
        build(carve, "incremental" => true)
        expect([output("index.html"), output("second.html")]).to all(include("second text"))
      end
    end

    it "rebuild the page when a plugin renders another excerpt after an edit" do
      write("_posts/frag.crv", "first text\n")
      %w[2026-01-01-post 2026-01-02-new].each { |name| write("_posts/#{name}.crv", "---\n---\n{{ '{{' }} frag.crv }}\n\nMore.\n") }
      jekyll = site(@out, "carve" => carve)
      allow(jekyll).to receive(:render).and_wrap_original do |original|
        original.call
        write("_posts/frag.crv", "second text\n")
        jekyll.posts.docs.first.data["excerpt"].output
      end
      jekyll.process
      build(carve, "incremental" => true)
      expect(output("index.html")).to include("second text")
    end

    context "with fragments only the excerpt names" do
      let(:fragments) { %w[a b].map { |name| File.join(@source, "_posts/#{name}.crv") } }

      before do
        write("_posts/2026-01-01-post.crv",
              "---\n---\n{% if page.id contains '#excerpt' %}{{ '{{' }} a.crv }}\n\n{{ '{{' }} b.crv }}{% endif %}\n<!--more-->\n")
      end

      # Render the excerpt before any page, as a plugin can, then call the block.
      def build_early(text)
        %w[a b].each { |name| write("_posts/#{name}.crv", "#{text}\n") }
        jekyll = site(@out, "carve" => carve, "excerpt_separator" => "<!--more-->")
        allow(jekyll).to receive(:render).and_wrap_original do |original|
          jekyll.posts.docs.last.data["excerpt"].output
          yield if block_given?
          original.call
        end
        jekyll.process
        fragments.map { |path| jekyll.regenerator.metadata.dig(path, "mtime") }
      end

      it "record every changed fragment" do
        build_early("first text")
        expect(build_early("second text")).to eq(fragments.map { |path| File.mtime(path) })
        expect(output("index.html")).to include("second text")
      end

      it "rebuild the page after an edit made before it is shown" do
        build_early("first text") { write("_posts/b.crv", "third text\n") }
        expect(output("index.html")).to include("first text")
        site(@out, "carve" => carve, "excerpt_separator" => "<!--more-->").process
        expect(output("index.html")).to include("third text")
      end
    end

    it "report a missing file the excerpt names differently" do
      write("_posts/2026-01-01-post.crv",
            "---\n---\n{% assign part = page.id | split: '#' | last %}{{ '{{' }} no-{{ part | slugify }}.crv }}\n\nMore.\n")
      build(carve)
      expect(warnings.grep(/include-not-found/).size).to eq(2)
    end

    it "rebuild a page showing an excerpt that shows another one" do
      write("_posts/frag.crv", "first text\n")
      post("{{ frag.crv }}\n\nMore.\n")
      write("_posts/2026-01-02-outer.crv", "---\n---\n{{ site.posts.last.excerpt | strip_html }}\n\nMore.\n")
      build(carve, "incremental" => true)
      expect(output("index.html")).to include("first text")
      write("_posts/frag.crv", "second text\n")
      build(carve, "incremental" => true)
      expect(output("index.html")).to include("second text")
    end

    it "report a directive that is one only in the excerpt" do
      post("{{ nope.crv }}<!--more-->other\n")
      build(carve, "excerpt_separator" => "<!--more-->")
      expect(warnings.grep(/include-not-found/)).to match([a_string_including("_posts/2026-01-01-post.crv")])
    end
  end

  describe "lint" do
    let(:carve) { { "lint" => "strict" } }

    it "accepts a link in the excerpt to a heading below it" do
      post("[jump](#Later)\n\n= Later\n")
      expect { build(carve) }.not_to raise_error
      expect(output("index.html")).to include('href="#Later"')
    end

    it "counts a finding inside the excerpt once" do
      post("[jump](#nope)\n\nMore.\n")
      expect { build(carve) }.to raise_error(Jekyll::Errors::FatalException, /carve.lint: 1 lint finding/)
      expect(warnings.grep(/broken-fragment-link/)).to match([a_string_including("_posts/2026-01-01-post.crv:4:1")])
    end
  end

  describe "the current document" do
    it "is dropped when a render fails, so a later direct conversion has no page" do
      write("_data/symbols.json", "{}")
      write("bad.crv", "---\n---\n{% include missing.html %}\n")
      jekyll = site(@out, "incremental" => false)
      allow(Jekyll.logger).to receive(:error)
      expect { jekyll.process }.to raise_error(IOError, /missing.html/)
      converter = jekyll.converters.grep(Jekyll::Carve::Converter).first
      expect(converter.convert("{{ _data/symbols.json }}\n")).to include("{{ _data/symbols.json }}")
    end

    it "is restored when a document renders inside another one" do
      write("_posts/frag.crv", "post fragment\n")
      post("{{ frag.crv }}\n")
      jekyll = site(@out, "incremental" => false)
      jekyll.reset
      jekyll.read
      outer = Object.new
      Jekyll::Carve::Rendering.with(outer)
      inner = jekyll.posts.docs.first
      inner.output = Jekyll::Renderer.new(jekyll, inner, jekyll.site_payload).run
      inner.trigger_hooks(:post_render)
      expect(inner.output).to include("post fragment")
      expect(Jekyll::Carve::Rendering.current).to equal(outer)
    end
  end
end
