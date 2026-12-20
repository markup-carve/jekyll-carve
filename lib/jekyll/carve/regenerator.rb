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
        @own_change[node] = entry.nil? || !(File.exist?(node) && entry["mtime"].eql?(File.mtime(node))) ||
                            IncludeEdges.unresolved_changed?(entry)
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
        modified = members.any? { |member| @own_change[member] || outside_modified?(member, members) }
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

    # The include edges a Carve render owns in a page's metadata entry.
    #
    # Jekyll only resets a page's `deps` when the page file itself changes, so
    # an edge to an include the page no longer reads (or that was deleted)
    # would stay, and a missing file answers modified on every build. Carve
    # edges are therefore recorded under `carve_deps` and dropped before each
    # render, which registers what it read again. Edges Liquid registered are
    # not listed there and stay. An include that did not resolve is watched
    # under `carve_unresolved` with the mtime it had (nil when absent), so a
    # created or repaired target rebuilds the page once.
    module IncludeEdges
      OWNED = "carve_owned"

      module_function

      # A page whose own file changed is re-added as Jekyll does for an own
      # change (all edges reset, Liquid registers its own again during this
      # render). Jekyll skips that when a dependency answered modified first,
      # and the page would then rebuild once more on the next build.
      #
      # An entry without the ownership mark (persisted by an older release)
      # keeps its edges as `carve_legacy`: one this render registers again is
      # claimed, one whose file is gone becomes a watch.
      def forget(regenerator, key)
        entry = regenerator.metadata[key]
        return unless entry

        if stale?(key, entry)
          regenerator.add(key)
          entry = regenerator.metadata[key]
        elsif !entry[OWNED]
          entry["carve_legacy"] = entry["deps"].dup
        end
        entry[OWNED] = true
        entry["deps"] -= Array(entry.delete("carve_deps"))
        entry.delete("carve_unresolved")
        drop_gone_legacy(entry)
      end

      # A gone legacy edge may be a layout or another plugin's, so it turns
      # into a `carve_gone` watch that lasts until the file comes back; that
      # rebuilds the page once, and whoever still reads the file registers it.
      def drop_gone_legacy(entry)
        gone_watch = entry.delete("carve_gone") || {}
        gone_watch.select! { |path, seen| state(path).eql?(seen) }
        legacy = Array(entry.delete("carve_legacy"))
        gone = legacy.reject { |dep| File.exist?(dep) }
        entry["deps"] -= gone
        gone.each { |dep| gone_watch[dep] = state(dep) }
        legacy -= gone
        entry["carve_legacy"] = legacy unless legacy.empty?
        entry["carve_gone"] = gone_watch unless gone_watch.empty?
      end

      def record(regenerator, key, target)
        return regenerator.add_dependency(key, target) unless regenerator.respond_to?(:metadata)

        refresh(regenerator, target)
        entry = regenerator.metadata[key]
        return if entry.nil?

        # An edge already present belongs to Liquid or another plugin, unless
        # an older release recorded it.
        legacy = Array(entry["carve_legacy"])
        claimable = legacy.include?(target) || !entry["deps"].include?(target)
        regenerator.add_dependency(key, target)
        return unless claimable && entry["deps"].include?(target)

        claim(entry, target)
        legacy.delete(target)
        legacy.empty? ? entry.delete("carve_legacy") : entry["carve_legacy"] = legacy
      end

      def claim(entry, target)
        owned = (entry["carve_deps"] ||= [])
        owned << target unless owned.include?(target)
      end

      def watch_unresolved(regenerator, key, target)
        entry = regenerator.metadata[key]
        return if entry.nil? || regenerator.disabled?

        (entry["carve_unresolved"] ||= {})[target] = state(target)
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

      def unresolved_changed?(entry)
        [entry["carve_unresolved"], entry["carve_gone"]].any? do |watch|
          watch.is_a?(Hash) && watch.any? { |path, seen| !state(path).eql?(seen) }
        end
      end
    end

    # Routes Jekyll's recursive dependency check through DependencyWalk.
    module CycleSafeRegenerator
      # A Carve page about to render drops its Carve edges here, once per
      # build: this is before any render hook or Liquid registers edges, so
      # theirs are never touched.
      def regenerate?(document)
        result = super
        forget_carve_edges(document) if result && !disabled? && (document.is_a?(Page) || document.is_a?(Document))
        result
      end

      # A build that failed before its metadata was written (`jekyll serve`
      # keeps this object) is rolled back to the metadata it started from, so
      # the pages it did not write stay pending.
      def clear_cache
        @metadata = @carve_snapshot if @carve_snapshot
        @carve_snapshot = disabled? ? nil : Marshal.load(Marshal.dump(metadata))
        @carve_forgotten = nil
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
        return super if entry["deps"].empty? && !entry["carve_unresolved"] && !entry["carve_gone"]

        DependencyWalk.new(self).modified?(path)
      end
    end
  end
end

Jekyll::Regenerator.prepend(Jekyll::Carve::CycleSafeRegenerator)
