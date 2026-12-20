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
        @own_change[node] = entry.nil? || !(File.exist?(node) && entry["mtime"].eql?(File.mtime(node)))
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

    # Routes Jekyll's recursive dependency check through DependencyWalk.
    module CycleSafeRegenerator
      private

      def existing_file_modified?(path)
        return super if metadata[path]["deps"].empty?

        DependencyWalk.new(self).modified?(path)
      end
    end
  end
end

Jekyll::Regenerator.prepend(Jekyll::Carve::CycleSafeRegenerator)
