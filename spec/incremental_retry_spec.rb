# frozen_string_literal: true

require "tmpdir"
require "jekyll-carve"

RSpec.describe "Incremental output freshness" do
  around do |example|
    Dir.mktmpdir do |dir|
      @source = File.join(dir, "src")
      @out = File.join(dir, "out")
      example.run
    end
  ensure
    Jekyll::Carve::Rendering.clear
  end

  def write(path, text)
    file = File.join(@source, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, text)
    File.utime(Time.now, File.mtime(file) + 10, file)
  end

  def site(dest = @out, **options)
    Jekyll::Site.new(Jekyll.configuration({
      "source" => @source, "destination" => dest, "incremental" => true, "quiet" => true,
      "collections" => { "notes" => { "output" => true } },
      "carve" => { "includes" => true }
    }.merge(options)))
  end

  it "repeats strict lint until the invalid edit is fixed on a reused site" do
    write("page.crv", "---\n---\nvalid\n")
    build = site("carve" => { "lint" => "strict" })
    build.process
    write("page.crv", "---\n---\n[x](#nope)\n")
    2.times do
      expect { build.process }.to raise_error(Jekyll::Errors::FatalException, /lint finding/)
    end
    write("page.crv", "---\n---\nfixed\n")
    build.process
    expect(File.read(File.join(@out, "page.html"))).to include("fixed")
  end

  def link(path, target)
    file = File.join(@source, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.symlink(File.join(@source, target), "#{file}.new")
    File.rename("#{file}.new", file)
  end

  it "refreshes each destination once after an include link moves" do
    write("_store/one.crv", "one body\n")
    write("_store/two.crv", "two body\n")
    link("_includes/ln.crv", "_store/one.crv")
    write("_notes/pg.crv", "---\nrender_with_liquid: false\n---\n{{ ../_includes/ln.crv }}\n")
    destinations = [@out, "#{@out}2"]
    destinations.each { |dest| site(dest).process }
    link("_includes/ln.crv", "_store/two.crv")
    destinations.reverse_each do |dest|
      site(dest).process
      page = File.join(dest, "notes/pg.html")
      expect(File.read(page)).to include("two body")
      File.utime(1, 1, page)
      site(dest).process
      expect(File.mtime(page)).to eq(Time.at(1))
    end
  end
end
