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
end
