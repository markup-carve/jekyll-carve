# frozen_string_literal: true

require_relative "incremental_output_site"

# An include whose path runs over a file named like the page's layout. While
# the layout reader gets no layout from that file, a dropped include needs no
# watch; the page still rebuilds once the layout can be read.
RSpec.describe "Incremental includes over a layout Jekyll does not read" do
  include_context "incremental output site"

  def place(path)
    File.join(@source, path).tap { |file| FileUtils.mkdir_p(File.dirname(file)) }
  end

  def link(path, target)
    file = place(path)
    File.symlink(File.expand_path(target, @source), "#{file}.new")
    File.rename("#{file}.new", file)
  end

  def replace_with_layout(path)
    file = place(path)
    FileUtils.rm_r(file) if File.symlink?(file) || File.exist?(file)
    write(path, "<main>{{ content }}</main>\n")
  end

  def page
    File.join(@out, "notes/pg.html")
  end

  def watched?(path)
    metadata = Marshal.load(File.binread(File.join(@source, ".jekyll-metadata")))
    metadata.fetch(File.join(@source, "_notes/pg.crv")).fetch("carve_watch", {}).key?(File.join(@source, path))
  end

  def rebuilt?(options)
    File.utime(1, 1, page)
    site(**options).process
    File.mtime(page) != Time.at(1)
  end

  def include_through(layout_file, name, options, drop: true)
    link("_includes/x.crv", layout_file)
    write("_store/body.crv", "body\n")
    write("_includes/frag.crv", "frag\n\n{{ x.crv }}\n")
    write("_notes/pg.crv", "---\nlayout: #{name}\nrender_with_liquid: false\n---\n\n{{ ../_includes/frag.crv }}\n")
    site(**options).process
    return unless drop

    write("_includes/frag.crv", "frag alone\n")
    site(**options).process
  end

  # Reason => [layout file, layout name, site options, setup, repair]
  {
    "missing" => ["_layouts/default.crv", "default", {}, -> {}, -> { replace_with_layout("_layouts/default.crv") }],
    "behind a dangling link" => [
      "_layouts/default.crv", "default", {},
      -> { link("_layouts/default.crv", "_store/gone.crv") },
      -> { write("_store/gone.crv", "<main>{{ content }}</main>\n") }
    ],
    "unreadable" => [
      "_layouts/default.crv", "default", {},
      -> { write("_layouts/default.crv", "<main>{{ content }}</main>\n") && File.chmod(0o000, place("_layouts/default.crv")) },
      -> { File.chmod(0o644, place("_layouts/default.crv")) }
    ],
    "in an unreadable directory" => [
      "_layouts/parts/default.crv", "parts/default", {},
      -> { write("_layouts/parts/default.crv", "<main>{{ content }}</main>\n") && File.chmod(0o311, place("_layouts/parts")) },
      -> { File.chmod(0o755, place("_layouts/parts")) }
    ],
    "a directory" => [
      "_layouts/default.crv", "default", {},
      -> { FileUtils.mkdir_p(place("_layouts/default.crv")) },
      -> { replace_with_layout("_layouts/default.crv") }
    ],
    "a link loop" => [
      "_layouts/default.crv", "default", {},
      -> { link("_layouts/default.crv", "_store/loop.crv") && link("_store/loop.crv", "_layouts/default.crv") },
      -> { replace_with_layout("_layouts/default.crv") }
    ],
    "below a symlinked directory" => [
      "_layouts/parts/default.crv", "parts/default", {},
      -> { write("_store/default.crv", "<main>{{ content }}</main>\n") && link("_layouts/parts", "_store") },
      -> { replace_with_layout("_layouts/parts") && FileUtils.rm(place("_layouts/parts")) && replace_with_layout("_layouts/parts/default.crv") }
    ],
    "a safe-mode link out of the source" => [
      "_layouts/default.crv", "default", { "safe" => true },
      -> { write("../one.crv", "<main>{{ content }}</main>\n") && link("_layouts/default.crv", "../one.crv") },
      -> { write("_store/in.crv", "<main>{{ content }}</main>\n") && link("_layouts/default.crv", "_store/in.crv") }
    ]
  }.each do |reason, (file, name, options, setup, repair)|
    context "when the layout is #{reason}" do
      before { instance_exec(&setup) }
      after { Dir.glob(File.join(@source, "_layouts/parts")).each { |dir| File.chmod(0o755, dir) } }

      it "retires the watch of a dropped include" do
        include_through(file, name, options)
        expect(watched?("_includes/x.crv")).to be(false)
        link("_includes/x.crv", "_store/body.crv")
        # Jekyll's own edge to a layout whose link dangles or loops answers
        # modified on every build, with or without an include.
        expect(rebuilt?(options)).to be(File.symlink?(place(file)) && !File.exist?(place(file)))
      end

      it "keeps the watch of an include still named" do
        include_through(file, name, options, drop: false)
        expect(watched?("_includes/x.crv")).to be(true)
        link("_includes/x.crv", "_store/body.crv")
        expect(rebuilt?(options)).to be(true)
      end

      it "rebuilds the page once the layout can be read" do
        include_through(file, name, options)
        instance_exec(&repair)
        expect(rebuilt?(options)).to be(true)
        expect(File.read(page)).to match(/<main>.*frag alone/m)
      end
    end
  end

  it "skips the page when a file below a symlinked layouts subdirectory moves" do
    write("_x/one.crv", "one\n")
    write("_x/two.crv", "two\n")
    link("_store/default.crv", "_x/one.crv")
    link("_layouts/parts", "_store")
    include_through("_layouts/parts/default.crv", "parts/default", {})
    link("_store/default.crv", "_x/two.crv")
    expect(rebuilt?({})).to be(false)
  end

  it "skips the page when a safe-mode layout link moves outside the source" do
    write("../one.crv", "one\n")
    write("../two.crv", "two\n")
    link("_layouts/default.crv", "../one.crv")
    options = { "safe" => true }
    include_through("_layouts/default.crv", "default", options)
    link("_layouts/default.crv", "../two.crv")
    expect(rebuilt?(options)).to be(false)
  end

  it "keeps the watch while the layout link out of the source is read without safe mode" do
    write("../one.crv", "<main>{{ content }}</main>\n")
    link("_layouts/default.crv", "../one.crv")
    include_through("_layouts/default.crv", "default", {})
    expect(watched?("_includes/x.crv")).to be(true)
    link("_includes/x.crv", "_store/body.crv")
    expect(rebuilt?({})).to be(true)
  end
end
