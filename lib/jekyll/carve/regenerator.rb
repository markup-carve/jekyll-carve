# frozen_string_literal: true

module Jekyll
  module Carve
    # Makes `Jekyll::Regenerator`'s dependency walk safe on a cycle.
    #
    # Jekyll walks `deps` recursively with no visited set, so any cycle in the
    # incremental metadata raises SystemStackError. Carve includes can form one
    # (a mutual include, a Liquid `include_relative` closing it, a theme page
    # filed under the key of a source file), and cycles persist in
    # `.jekyll-metadata`, so edges cannot simply be refused at registration:
    # refusing `b -> a` would also leave `b` stale when `a` changes.
    #
    # A path already on the walk counts as unmodified for the edge that leads
    # back to it; the frame that owns it decides. Any frame whose `false` rested
    # on such an edge drops that cached answer, so a later lookup walks it again
    # once the cycle's root is settled. A `true` is always final.
    module CycleSafeRegenerator
      private

      def existing_file_modified?(path)
        walk = (@carve_walk ||= {})
        if walk.key?(path)
          @carve_low = [@carve_low, walk[path]].min
          return false
        end

        depth = walk[path] = walk.size
        outer_low = @carve_low
        @carve_low = Float::INFINITY
        begin
          modified = super
          cache.delete(path) if !modified && @carve_low < depth
          modified
        ensure
          walk.delete(path)
          @carve_low = [outer_low || Float::INFINITY, @carve_low].min
        end
      end
    end
  end
end

Jekyll::Regenerator.prepend(Jekyll::Carve::CycleSafeRegenerator)
