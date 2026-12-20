# frozen_string_literal: true

module Jekyll
  module Carve
    # Invert the previous build's direct input edges once per destination.
    # Consumers can be checked before their dependencies render. Each input
    # and edge is visited at most once during propagation, including cycles.
    class OutputGraph
      def initialize(site)
        @site = site
        @destination = IncludeEdges.resolve(site.dest)
        @consumers = {}
        @stale = Set.new
        @selection = LayoutSelection.new(site, site.layouts)
        @changed = Set.new
        @covered = Set.new
        site.pages.each { |page| collect(site.in_source_dir(page.relative_path), page) }
        site.collections.each_value do |collection|
          collection.docs.each { |doc| collect(doc.path, doc) }
        end
        propagate(@changed.to_a)
      end

      def stale?(key)
        @stale.include?(key)
      end

      def changed(key)
        propagate([key]) if @changed.add?(key)
      end

      def covered?(key)
        @covered.include?(key)
      end

      private

      def collect(key, document)
        outputs = @site.regenerator.metadata.dig(key, IncludeEdges::OUTPUTS)
        return unless outputs

        # Do not memoize another document's destination before its hooks.
        copy = document.clone(freeze: false)
        return if copy.is_a?(Document) && !copy.write?

        snapshot = outputs[IncludeEdges.output_path(copy)]
        unless snapshot && snapshot["destination"] == @destination
          @changed.add(key)
          return
        end

        @covered.add(key)
        register(key, snapshot["includes"])
        register(key, snapshot["layout_files"])
        register(key, snapshot.fetch("indirect", {}))
        @changed.add(key) if selection_changed?(snapshot, copy)
      end

      def register(key, observations)
        observations.each do |path, state|
          (@consumers[path] ||= []) << key
          @changed.add(key) unless @site.carve_file_state(path).eql?(state)
        end
      end

      def selection_changed?(snapshot, document)
        return true if LayoutReport.resolution_changed?(@site, snapshot)

        requested = document.data["layout"]
        return true unless requested&.to_s == snapshot["requested"] && LayoutSelection.key(requested).eql?(snapshot["raw"])

        choices = snapshot["layouts"]
        return true unless @selection.inputs(choices.keys).eql?(choices)

        initial = snapshot["renderer"]
        layouts = document.respond_to?(:renderer) ? document.renderer.layouts : @site.layouts
        renderer = layouts.equal?(@site.layouts) ? @selection : LayoutSelection.new(@site, layouts)
        !renderer.inputs(initial.keys).eql?(initial)
      end

      def propagate(pending)
        until pending.empty?
          key = pending.pop
          @consumers[key]&.each do |consumer|
            pending << consumer if @stale.add?(consumer)
          end
        end
      end
    end
  end
end
