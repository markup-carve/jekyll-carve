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
        @paths = {}
        @tracked = {}
        @upstream = {}
        @checked = Set.new
        site.pages.each { |page| collect(site.in_source_dir(page.relative_path), page) }
        site.collections.each_value do |collection|
          collection.docs.each { |doc| collect(doc.path, doc) }
        end
        @tracked.each do |key, pairs|
          pairs.each do |snapshot, _|
            snapshot.fetch("upstream", {}).each do |source, prior|
              next if prior == paths(source)

              @changed.add(key)
              @stale.add(key)
            end
          end
        end
        propagate(@changed.to_a)
      end

      def paths(key)
        @paths.fetch(key, []).sort
      end

      def after_render
        @checked.clear
        @selection = LayoutSelection.new(@site, @site.layouts)
      end

      def stale?(key)
        return true if @stale.include?(key)

        pending = @upstream.fetch(key, []).dup
        until pending.empty?
          source = pending.pop
          next unless @checked.add?(source)

          @tracked[source]&.each do |snapshot, document|
            changed(source) if selection_changed?(snapshot, document)
          end
          pending.concat(@upstream.fetch(source, []))
        end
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
        return unless outputs || document.extname == ".crv"

        # Do not memoize another document's destination before its hooks.
        copy = document.clone(freeze: false)
        copy.instance_variable_set(:@renderer, nil)
        copy.instance_variable_set(:@destination, nil)
        return if copy.is_a?(Document) && !copy.write?

        path = IncludeEdges.output_path(copy)
        (@paths[key] ||= []) << path
        snapshot = outputs&.fetch(path, nil)
        unless snapshot && snapshot["destination"] == @destination
          @changed.add(key)
          return
        end

        @covered.add(key)
        (@tracked[key] ||= []) << [snapshot, document]
        register(key, snapshot["includes"])
        register(key, snapshot["layout_files"])
        register(key, snapshot.fetch("indirect", {}))
        @changed.add(key) if selection_changed?(snapshot, document)
      end

      def register(key, observations)
        observations.each do |path, state|
          (@consumers[path] ||= []) << key
          (@upstream[key] ||= []) << path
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
