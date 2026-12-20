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
      attr_reader :rules, :files, :inputs, :initial, :requested

      def initialize(requested, site)
        @requested = requested
        @rules = {}
        @files = {}
        @inputs = {}
        @initial = requested && requested != "none" ? site.carve_initial_inputs([requested]) : {}
        @dependencies = Set.new
      end

      def dependency(path)
        @dependencies.add(path)
      end

      def stage(entry, output, includes)
        @entry = entry
        @output = output
        @includes = includes
        @dependencies.each do |path|
          next if @files.key?(path) || includes.key?(path)

          @includes[path] = IncludeEdges.state(path)
        end
      end

      def written(page)
        return unless @entry && @output == IncludeEdges.output_path(page)

        snapshots = (@entry[IncludeEdges::OUTPUTS] ||= {})
        snapshots[@output] = {
          "source" => @entry["mtime"], "includes" => @includes,
          "requested" => @requested, "renderer" => @initial,
          "layouts" => @inputs, "layout_files" => @files
        }
        @entry = nil
      end

      def request(site, map, name, first: false)
        return if name.nil?

        @name = first ? name.to_s : name
        @name = String.new(@name) if @name.is_a?(String)
        unless [String, Integer, Float, Symbol, TrueClass, FalseClass].any? { |type| @name.is_a?(type) }
          @name = nil
          return
        end
        @rules[@name] = map.instance_variable_get(:@carve_layout_filter) ||
                        site.instance_variable_get(:@carve_layout_filter)
        if first
          @initial.merge!(site.carve_initial_inputs([@name]))
        else
          @inputs.merge!(site.carve_layout_inputs([@name]))
        end
      end

      def use(site, layout)
        @rules[@name] = layout.instance_variable_get(:@carve_layout_filter) || @rules[@name] if @name
        path, seen = layout.instance_variable_get(:@carve_read_state)
        if path
          @files[path] = seen
          canonical = layout.instance_variable_get(:@carve_reader_name)
          if canonical
            selection = site.carve_layout_inputs([canonical])
            @inputs.merge!(selection) if selection[canonical] == [path, seen]
          end
        elsif layout.respond_to?(:path) && layout.path
          @files[layout.path] = IncludeEdges.state(layout.path)
        end
        request(site, site.layouts, layout.data["layout"])
      end
    end

    module ConverterReports
      # Before a Carve page renders, open the report of the includes it reads
      # (see Jekyll::Carve::IncludeEdges.reconcile).
      def open_include_report(document)
        regenerator = document.site&.regenerator
        key = include_edges_key(document)
        return if key.nil? || !document.respond_to?(:destination) || !regenerator.respond_to?(:carve_reports)
        return if regenerator.disabled? || !document.site.carve_rendering?(document)

        document.site.carve_layout_report(document)
        regenerator.carve_reports[[key, document]] = Set.new
      end

      # Once every page rendered, retire the include watches no page reports.
      def reconcile_include_edges(site)
        regenerator = site.regenerator
        return if !regenerator.respond_to?(:carve_reports) || regenerator.disabled?

        Jekyll::Carve::IncludeEdges.reconcile(regenerator)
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


Jekyll::Hooks.register %i[pages documents], :post_write do |document|
  document.site.carve_written(document) if document.site.respond_to?(:carve_written)
end
