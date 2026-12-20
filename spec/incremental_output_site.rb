# frozen_string_literal: true

require "tmpdir"
require "jekyll-carve"

RSpec.shared_context "incremental output site" do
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
end
