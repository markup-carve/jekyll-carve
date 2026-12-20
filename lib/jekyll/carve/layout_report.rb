# frozen_string_literal: true

module Jekyll
  module Carve
    # Keep the filter for missing entries with the map that the reader
    # returned. Hash#replace otherwise leaves the old map's attributes intact.
    module ReaderMap
      def dup
        super.extend(ReaderMap)
      end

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

    # Freeze reader choices before document hooks mutate the layout objects.
    class LayoutSelection
      def initialize(site, layouts, baseline: nil, request: nil)
        @baseline = baseline
        @choices = {}
        if baseline
          # Only walk the requested chain per document. Other names first
          # supplied by document hooks use the pre-hook reader snapshot.
          name = request
          # A renderer override may have the same key as its site parent.
          # Its initial choice is stored separately in the renderer report.
          unless layouts.equal?(site.layouts)
            inner = layouts[name] unless name.nil?
            name = inner&.data&.fetch("layout", nil)
          end
          until name.nil? || @choices.key?(name)
            layout = site.layouts[name]
            @choices[name] = choice(site, layout)
            break unless layout

            name = layout.data["layout"]
          end
        else
          @choices = layouts.transform_values { |layout| choice(site, layout) }
        end
      end

      def choice(site, layout)
        return unless layout

        file = layout.instance_variable_get(:@carve_read_state)
        unless file
          path = layout.path if layout.respond_to?(:path)
          file = [path, path && site.carve_file_state(path)]
        end
        parent = layout.data["layout"] if layout.respond_to?(:data)
        # Jekyll loads metadata before configured plugins. Store only
        # built-in types and distinguish unsupported keys from no parent.
        { "file" => file, "parent" => self.class.key(parent), "has_parent" => !parent.nil? }
      end

      def inputs(names)
        names.to_h do |name|
          [name, @choices.fetch(name) { @baseline&.fetch(name, nil) }]
        end
      end

      def fetch(name, default)
        @choices.fetch(name, default)
      end

      # Unknown plugin keys may hold objects that Marshal cannot persist.
      def self.key(value)
        return String.new(value) if value.is_a?(String)
        return Date.jd(value.jd, value.start) if value.instance_of?(Date)
        return Time.at(value.to_r) if value.instance_of?(Time)
        return value if [Integer, Float, Symbol, TrueClass, FalseClass].include?(value.class)

        nil
      end
    end

    # Registrations outside the active Carve render may be site hooks or
    # transitively reachable edges. Defer unrelated pages' file probes.
    class BuildDependencies
      def initialize(regenerator)
        @regenerator = regenerator
        @active = {}
        @edges = {}
        @known = {}
      end

      def register(source, target, probe:)
        targets = (@edges[source] ||= {})
        targets[target] = true
        @known[target] = IncludeEdges.state(target) if probe && !@known.key?(target)
      end

      def rendered(key, dependencies, files)
        active = (@active[key] ||= {})
        active.merge!(dependencies).merge!(files)
      end

      def reachable(root, direct, files)
        states = direct.merge(files)
        pending = states.keys << root
        seen = Set.new
        until pending.empty?
          key = pending.pop
          next unless seen.add?(key)

          targets(key, root).each do |path|
            next if path == root || states.key?(path)

            states[path] = observed(key, path)
            pending << path
          end
        end
        states.except(*files.keys)
      end

      private

      def targets(key, root)
        registered = @edges.fetch(key, {}).keys
        return registered if key == root
        return registered | @active[key].keys if @active.key?(key)

        # A skipped dependency registered its own edges in an earlier build.
        prior = @regenerator.metadata.dig(key, "deps") || []
        registered | prior.map(&:to_s)
      end

      def observed(key, path)
        return @active[key][path] if @active[key]&.key?(path)

        @known.fetch(path) { @known[path] = IncludeEdges.state(path) }
      end
    end

    # A report belongs to one render. Record actual objects as Jekyll visits
    # them, so the renderer owns cycle detection and parent resolution.
    class LayoutReport
      attr_reader :rules, :files, :inputs, :initial, :requested

      def initialize(requested, site, external, key)
        @key = key
        @external = external
        @requested = requested
        @rules = {}
        @files = {}
        @inputs = {}
        @initial = requested && requested != "none" ? site.carve_initial_inputs([requested]) : {}
        @dependencies = {}
      end

      def dependency(path)
        @dependencies[path] = IncludeEdges.state(path) unless @dependencies.key?(path) || @files.key?(path)
      end

      def stage(entry, output)
        @external.rendered(@key, @dependencies, @files)
        @entry = entry
        @output = output
      end

      def written(page)
        return unless @entry && @output == IncludeEdges.output_path(page)

        snapshots = (@entry[IncludeEdges::OUTPUTS] ||= {})
        return snapshots.delete(@output) if @incomplete

        snapshots[@output] = {
          "source" => @entry["mtime"], "includes" => @external.reachable(@key, @dependencies, @files),
          "requested" => @requested, "renderer" => @initial,
          "layouts" => @inputs, "layout_files" => @files
        }
        @entry = nil
      end

      def request(site, map, name, first: false)
        return if name.nil?

        @name = LayoutSelection.key(first ? name.to_s : name)
        if @name.nil?
          @incomplete = true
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
            @inputs.merge!(selection) if selection[canonical]&.fetch("file") == [path, seen]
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
