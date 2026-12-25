# frozen_string_literal: true

module Jekyll
  module Carve
    # Which files the layout reader gets a requested layout from. A dropped
    # include running over a layout file Jekyll does not read trades its watch
    # for these reads, kept per metadata entry: they change when a layout can
    # be read, not when a link behind an unread one moves.
    module LayoutReads
      KEY = "carve_layout_reads"

      module_function

      # The entries of `dir` (or a subdirectory) named like the layout, as
      # paths relative to `dir`, under the recorded name rules.
      def entries(dir, name, rules)
        sub = File.dirname(name)
        Dir.children(File.join(dir, sub))
           .select { |child| child.b.match?(/\A[^.].*\./mn) && child.split(".")[0..-2].join(".") == File.basename(name) }
           .map { |child| sub == "." ? child : File.join(sub, child) }
           .select { |relative| IncludeEdges.layout_entry?(rules, relative) }
      end

      # Whether `LayoutReader` gets a layout with content from `relative` in
      # `dir` now. No rules recorded counts as read.
      def read?(rules, dir, relative)
        rules.nil? || (listed?(rules, dir, relative) && loads?(File.join(dir, relative)))
      end

      # Whether the reader takes the entry at all: no subdirectory it cannot
      # list or `Dir["**/*.*"]` does not enter (a symlink), and in safe mode
      # no link out of the source.
      def listed?(rules, dir, relative)
        return true if rules.nil?
        return rules.any? { |part| listed?(part, dir, relative) } if rules.is_a?(Array)
        return false unless IncludeEdges.layout_entry?(rules, relative) && File.readable?(dir)
        return false unless Pathname.new(relative).dirname.descend.all? { |sub| entered?(File.join(dir, sub)) }

        path = File.join(dir, relative)
        !rules["safe"] || !File.symlink?(path) || File.realpath(path).start_with?(rules["source"])
      rescue SystemCallError
        false
      end

      def entered?(directory)
        !File.symlink?(directory) && File.readable?(directory)
      end

      # Jekyll makes an empty layout of an entry it lists but cannot load (a
      # directory, an unreadable file, a link that dangles or loops).
      def loads?(path)
        File.file?(path) && File.readable?(path)
      end

      # The entries the reader takes; one it cannot load has no file state,
      # as nothing behind it matters.
      def state(dir, name, rules)
        entries(dir, name, rules).sort.select { |relative| listed?(rules, dir, relative) }.map do |relative|
          path = File.join(dir, relative)
          [relative, loads?(path) ? IncludeEdges.state(path) : nil]
        end
      rescue SystemCallError, ArgumentError, EncodingError
        []
      end

      # Keep the reads of every layout the entry's outputs request.
      def add(entry, requested)
        store(entry, triples(requested))
      end

      # Drop the reads of layouts no output requests any more; one still
      # requested under other settings is read with those from now on.
      def prune(entry, requested)
        return unless entry.key?(KEY)

        watched = records(entry).map { |record| record.take(2) }
        store(entry, triples(requested).select { |triple| watched.include?(triple.take(2)) }, keep: false)
      end

      def triples(requested)
        requested.flat_map do |names, dirs, rules|
          Array(dirs).product(names).map { |dir, name| [dir, name, rules] }
        end.uniq
      end

      def store(entry, wanted, keep: true)
        known = records(entry).to_h { |record| [record.take(3), record] }
        wanted.each { |triple| known[triple] ||= triple + [state(*triple)] }
        known.select! { |triple, _| wanted.include?(triple) } unless keep
        known.empty? ? entry.delete(KEY) : entry[KEY] = known.values
      end

      # Whether the reader gets something else now; that is recorded at once.
      def settle(entry)
        changed = records(entry).reject { |record| current?(record) }
        changed.each { |record| record[3] = state(*record.take(3)) }
        !changed.empty?
      end

      def records(entry)
        valid?(entry[KEY]) ? entry[KEY] : []
      end

      def valid?(records)
        records.is_a?(Array) && records.all? do |record|
          record.is_a?(Array) && record.size == 4 && OutputSnapshot.paths?(record.take(2)) &&
            (record[2].nil? || OutputSnapshot.valid_rules?(record[2]))
        end
      end

      def current?(record)
        state(*record.take(3)).eql?(record[3])
      end

      def snapshot(entry)
        records(entry).map(&:dup)
      end
    end
  end
end
