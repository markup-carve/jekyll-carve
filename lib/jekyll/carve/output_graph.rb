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
        @inputs = {}
        @live = site.pages.map { |page| site.in_source_dir(page.relative_path) }.to_set
        site.collections.each_value { |collection| collection.docs.each { |doc| @live.add(doc.path) } }
        collect
        propagate
      end

      def stale?(key)
        @stale.include?(key)
      end

      private

      def collect
        @site.regenerator.metadata.each do |key, entry|
          next unless @live.include?(key)

          entry.fetch(IncludeEdges::OUTPUTS, {}).each_value do |snapshot|
            next unless snapshot["destination"] == @destination

            @inputs[key] ||= true
            register(key, snapshot["includes"])
            register(key, snapshot["layout_files"])
            register(key, snapshot.fetch("indirect", {}))
            @inputs[key] = :changed if selection_changed?(snapshot)
          end
        end
      end

      def register(key, observations)
        observations.each do |path, state|
          (@consumers[path] ||= []) << key
          @inputs[key] = :changed unless @site.carve_file_state(path).eql?(state)
        end
      end

      def selection_changed?(snapshot)
        choices = snapshot["layouts"]
        return true unless @selection.inputs(choices.keys).eql?(choices)
        return false unless snapshot["site_renderer"]

        initial = snapshot["renderer"]
        !@selection.inputs(initial.keys).eql?(initial)
      end

      def propagate
        pending = @inputs.filter_map { |key, status| key if status == :changed }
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
