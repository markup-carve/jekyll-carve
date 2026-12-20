# frozen_string_literal: true

module Jekyll
  module Carve
    # Decides `Jekyll::Regenerator#modified?` for a path without recursion.
    #
    # Jekyll walks `deps` recursively with no visited set, so any cycle in the
    # incremental metadata raises SystemStackError. Carve includes can form one
    # (a mutual include, a Liquid `include_relative` closing it, a theme page
    # filed under the key of a source file), and cycles persist in
    # `.jekyll-metadata`, so edges cannot simply be refused at registration:
    # refusing `b -> a` would also leave `b` stale when `a` changes.
    #
    # The walk groups the reachable graph into strongly connected components
    # (iterative Tarjan), so a cycle is one unit: modified when any member's own
    # file changed or any dependency outside it is modified. Results match
    # Jekyll's on acyclic graphs, including which changed files are re-added.
    class DependencyWalk
      def initialize(regenerator)
        @regenerator = regenerator
        @index = {}
        @low = {}
        @stack = []
        @on_stack = {}
        @own_change = {}
        @watch_fired = {}
        @deps = {}
      end

      def modified?(root)
        enter(root)
        frames = [[root, 0]]
        frames = step(frames) until frames.empty?
        @regenerator.cache[root]
      end

      private

      def cache
        @regenerator.cache
      end

      def step(frames)
        node, position = frames.last
        dep = @deps[node][position]
        return finish(frames) if dep.nil?

        frames.last[1] += 1
        if cache[dep] && !@on_stack[dep]
          # Like Jekyll, stop at the first modified dependency: the rest stay
          # unvisited, so their changes are still pending if this build fails.
          frames.last[1] = @deps[node].size
        elsif !@index.key?(dep) && !cache.key?(dep)
          enter(dep)
          frames << [dep, 0]
        elsif @on_stack[dep]
          @low[node] = [@low[node], @index[dep]].min
        end
        frames
      end

      def finish(frames)
        node, = frames.pop
        parent, = frames.last
        @low[parent] = [@low[parent], @low[node]].min if parent
        settle(node) if @low[node] == @index[node]
        frames.last[1] = @deps[parent].size if parent && cache[node] && !@on_stack[node]
        frames
      end

      def enter(node)
        @index[node] = @low[node] = @index.size
        @stack << node
        @on_stack[node] = true
        entry = @regenerator.metadata[node]
        @deps[node] = entry ? entry["deps"].dup : []
        @own_change[node] = entry.nil? || !(File.exist?(node) && entry["mtime"].eql?(File.mtime(node)))
        @watch_fired[node] = entry && IncludeEdges.watch_fired?(entry)
      end

      # Pop the component rooted at `node` and give every member one answer.
      def settle(node)
        members = Set.new
        loop do
          member = @stack.pop
          @on_stack.delete(member)
          members << member
          break if member == node
        end
        modified = members.any? do |member|
          @own_change[member] || @watch_fired[member] || outside_modified?(member, members)
        end
        members.each { |member| record(member, modified, members) }
      end

      def outside_modified?(member, members)
        @deps[member].any? { |dep| !members.include?(dep) && cache[dep] }
      end

      # Jekyll re-adds a changed file only when no dependency already answered
      # true; inside a cycle, the other members do not count, or a changed
      # member would never be re-added and would rebuild on every build.
      def record(member, modified, members)
        @regenerator.add(member) if @own_change[member] && !outside_modified?(member, members)
        cache[member] = modified
      end
    end

    # Keeps a Carve page's dependencies from answering modified forever.
    #
    # Jekyll resets a page's `deps` only when the page file itself changes,
    # and a dependency whose file is gone answers modified on every check. So
    # when a Carve page renders, an edge to a file that no longer exists is
    # turned into a watch under `carve_watch` (path to file state), which
    # fires once the file comes back. Edges to existing files are left alone:
    # they never cause a rebuild on their own, and they may belong to Liquid,
    # a layout, another plugin or another page generated from the same
    # source. An include that did not resolve is watched the same way.
    module IncludeEdges
      WATCH = "carve_watch"

      module_function

      # A page whose own file changed is re-added as Jekyll does for an own
      # change (edges reset; every hook, Liquid and Carve register theirs
      # again during this render). Jekyll skips that when a dependency
      # answered modified first, and the page would rebuild once more.
      def forget(regenerator, key)
        entry = regenerator.metadata[key]
        return unless entry
        return regenerator.add(key) if stale?(key, entry)

        watch = entry.delete(WATCH) || {}
        watch.select! { |path, seen| state(path).eql?(seen) }
        gone = entry["deps"].reject { |dep| File.exist?(dep) }
        entry["deps"] -= gone
        gone.each { |dep| watch[dep] = state(dep) }
        entry[WATCH] = watch unless watch.empty?
      end

      def record(regenerator, key, target)
        refresh(regenerator, target) if regenerator.respond_to?(:metadata)
        regenerator.add_dependency(key, target)
      end

      def watch(regenerator, key, target)
        entry = regenerator.metadata[key]
        return if entry.nil? || regenerator.disabled?

        (entry[WATCH] ||= {})[target] = state(target)
      end

      # A fragment no page renders is re-added only by a dependency walk that
      # reaches it; one that was deleted and re-created would otherwise keep
      # its old mtime and rebuild its includer once more.
      def refresh(regenerator, target)
        entry = regenerator.metadata[target]
        regenerator.add(target) if entry && entry["deps"].empty? && stale?(target, entry)
      end

      def stale?(path, entry)
        File.exist?(path) && !entry["mtime"].eql?(File.mtime(path))
      end

      # The path itself (a symlink is not followed) and what it leads to, plus
      # readability: a chmod or a re-pointed link repairs a target without
      # touching the mtime of the other.
      def state(path)
        link = File.lstat(path)
        target = File.exist?(path) ? File.stat(path) : nil
        [link.mtime, link.ino, target&.mtime, target&.ino, File.readable?(path)]
      rescue SystemCallError
        nil
      end

      def watch_fired?(entry)
        watch = entry[WATCH]
        watch.is_a?(Hash) && watch.any? { |path, seen| !state(path).eql?(seen) }
      end
    end

    # Routes Jekyll's recursive dependency check through DependencyWalk.
    module CycleSafeRegenerator
      # A Carve page about to render settles its edges here, once per key and
      # build, before any render hook or Liquid registers edges.
      def regenerate?(document)
        result = super
        forget_carve_edges(document) if result && !disabled? && (document.is_a?(Page) || document.is_a?(Document))
        result
      end

      # Called from the `:site, :after_reset` hook. A build that failed before
      # its metadata was written (`jekyll serve` keeps this object) is rolled
      # back to the metadata it started from, so the pages it did not write
      # stay pending.
      def begin_carve_build
        @carve_forgotten = nil
        return @carve_snapshot = nil if disabled?

        @metadata = @carve_snapshot if @carve_snapshot
        @carve_snapshot = Marshal.load(Marshal.dump(metadata))
      end

      def clear
        @carve_snapshot = nil
        super
      end

      def write_metadata
        @carve_snapshot = nil
        super
      end

      private

      def forget_carve_edges(document)
        Array(site.converters).each do |converter|
          next unless converter.is_a?(Jekyll::Carve::Converter)

          key = converter.include_edges_key(document)
          forgotten = (@carve_forgotten ||= {})
          next if key.nil? || forgotten.key?(key)

          forgotten[key] = true
          IncludeEdges.forget(self, key)
        end
      end

      def existing_file_modified?(path)
        entry = metadata[path]
        return super if entry["deps"].empty? && !entry[IncludeEdges::WATCH]

        DependencyWalk.new(self).modified?(path)
      end
    end
  end
end

Jekyll::Regenerator.prepend(Jekyll::Carve::CycleSafeRegenerator)
