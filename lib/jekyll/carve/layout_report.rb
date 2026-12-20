# frozen_string_literal: true

module Jekyll
  module Carve
    # Keep the filter for missing entries with the map that the reader
    # returned. Hash#replace otherwise leaves the old map's attributes intact.
    module ReaderMap
      def replace(other)
        super.tap { @carve_layout_filter = other.instance_variable_get(:@carve_layout_filter) }
      end

      def select(&block)
        return super unless block

        super.tap do |selected|
          selected.extend(ReaderMap)
          selected.instance_variable_set(:@carve_layout_filter, @carve_layout_filter)
        end
      end
    end

    # A report belongs to one render. Record actual objects as Jekyll visits
    # them, so the renderer owns cycle detection and parent resolution.
    class LayoutReport
      attr_reader :rules, :files, :inputs, :initial

      def initialize
        @rules = {}
        @files = {}
        @inputs = {}
        @initial = {}
      end

      def request(site, map, name, first: false)
        return if name.nil?

        @name = name.to_s
        @rules[@name] = map.instance_variable_get(:@carve_layout_filter) ||
                        site.instance_variable_get(:@carve_layout_filter)
        if first
          @initial = site.carve_initial_inputs([@name])
        else
          @inputs.merge!(site.carve_layout_inputs([@name]))
        end
      end

      def use(site, layout)
        @rules[@name] = layout.instance_variable_get(:@carve_layout_filter) || @rules[@name] if @name
        canonical = layout.instance_variable_get(:@carve_reader_name)
        @inputs.merge!(site.carve_layout_inputs([canonical])) if canonical.is_a?(String)
        path, seen = layout.instance_variable_get(:@carve_read_state)
        if path
          @files[path] = seen
        elsif layout.respond_to?(:path) && layout.path
          @files[layout.path] = IncludeEdges.state(layout.path)
        end
        request(site, site.layouts, layout.data["layout"])
      end
    end

    module LayoutUse
      def place_in_layouts(content, payload, info)
        if site.carve_rendering?(document) && site.regenerator.carve_reporting?(document)
          @carve_report = site.carve_layout_report(document)
          @carve_report.request(site, layouts, document.data["layout"], first: true)
        end
        super
      ensure
        @carve_report = nil
      end

      private

      def render_layout(output, layout, info)
        @carve_report&.use(site, layout)
        super
      end
    end
  end
end
