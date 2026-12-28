# frozen_string_literal: true

module Jekyll
  module Carve
    # A failed process may have advanced metadata for any subset of the
    # site, even when no output was written. Retry through a complete pass
    # without rolling back plugin changes or already written files.
    module PermalinkWrites
      attr_accessor :carve_move

      def []=(name, value)
        super.tap { @carve_move&.call if name == "permalink" }
      end
      alias store []=

      def merge!(*others)
        previous = fetch("permalink", nil)
        super.tap { @carve_move&.call unless previous.eql?(fetch("permalink", nil)) }
      end
      alias update merge!
    end

    module DeferredOutput
      def output
        value = super
        return value unless value.nil?

        site.carve_post_render_output(self)
        super
      end
    end

    module RetryBuild
      def render
        return super unless incremental?

        @carve_external ||= BuildDependencies.new(regenerator)
        @carve_root = IncludeEdges.resolve(dest)
        @carve_producers = {}
        @carve_supplier_records = {}
        @carve_replayed = false
        @carve_inspected = false
        @carve_original = @carve_selection = nil
        @carve_signature = nil
        @carve_fingerprints = {}.compare_by_identity
        @carve_skipped = {}.compare_by_identity
        @carve_replay = []
        @carve_files = {}
        @carve_layout_states = {}
        @carve_graph = @carve_settings = @carve_live = @carve_configured = nil
        @carve_writers = nil
        @carve_written = {}.compare_by_identity
        @carve_unwritten = {}
        @carve_reports = {}.compare_by_identity
        super.tap do
          @carve_post_render = false
          carve_graph.final_destinations
          carve_replay_writers unless @carve_replay.empty?
          if @carve_replayed
            converters.grep(Jekyll::Carve::Converter).each do |converter|
              converter.reconcile_include_edges(self)
              converter.check_lint!
            end
          end
          carve_graph.retire_outputs
        end
      ensure
        @carve_left = carve_tables.inspect if @carve_configured
        @carve_post_render = false
        @carve_graph&.stop_watching_moves
      end

      def carve_post_render!
        return unless incremental?

        @carve_post_render = true
        carve_graph.watch_moves
      end

      def carve_post_render_output(document)
        return unless @carve_post_render && !@carve_replaying && @carve_skipped.key?(document)

        if @carve_inspected
          carve_graph.check_moves
          carve_graph.check_destination(document)
        else
          @carve_inspected = true
          carve_graph.final_destinations
        end
        carve_replay_writers unless @carve_replay.empty?
      end

      attr_reader :carve_original_rules, :carve_original_map

      def carve_original_inputs(names)
        @carve_original.inputs(names)
      end

      def carve_layout_inputs(names)
        @carve_effective.inputs(names)
      end

      def carve_renderer_inputs(snapshot, selection = @carve_initial)
        choices = selection.inputs(snapshot["renderer"].keys)
        choices.merge!(carve_original_inputs([snapshot["local"]])) unless snapshot["local"].nil?
        choices
      end

      def carve_initial_inputs(names)
        @carve_initial.inputs(names)
      end

      def carve_rendering?(page)
        @carve_document.equal?(page)
      end

      def carve_layout_state(path, seen)
        @carve_layout_states.fetch(path) { @carve_layout_states[path] = seen }
      end

      attr_reader :carve_reader_filter

      def carve_raw_request
        @carve_raw
      end

      # Page and document hooks run from here on, so the configuration is read first.
      def render_docs(payload)
        carve_configuration if incremental?
        super
      end

      def carve_settings
        @carve_settings ||= carve_fingerprints(carve_configuration)
      end

      # The settings a page or excerpt rendering now gets, hooks included. Tables
      # are compared as text, as the order of a symbol map counts too.
      def carve_live_settings
        tables = converters.grep(Jekyll::Carve::Converter).map(&:carve_render_config)
        text = tables.inspect
        @carve_live = [text, carve_fingerprints(tables)] unless @carve_live && @carve_live.first == text
        @carve_live.last
      end

      def carve_configuration
        return @carve_base if @carve_configured

        @carve_configured = true
        # On a reused site, what a page hook left behind is not configuration.
        tables = carve_tables
        @carve_base = carve_copy(tables) unless @carve_base && @carve_left == tables.inspect
        @carve_base
      end

      def carve_tables
        converters.grep(Jekyll::Carve::Converter).map(&:carve_config)
      end

      def carve_fingerprints(tables)
        converters.grep(Jekyll::Carve::Converter).zip(tables).map { |converter, carve| converter.settings_fingerprint(carve) }
      end

      def carve_copy(value)
        case value
        when Hash then value.to_h { |key, item| [key, carve_copy(item)] }
        when Array then value.map { |item| carve_copy(item) }
        when String then value.dup
        else value
        end
      end

      def carve_rendered_with(document, settings)
        if carve_rendering?(document)
          carve_layout_report(document).rendered_with(settings)
        elsif @carve_other_document && @carve_candidate.equal?(document)
          @carve_shown |= [settings]
        end
      end

      def carve_graph
        @carve_graph ||= OutputGraph.new(self)
      end

      def carve_registrations(key)
        @carve_external.initial(key)
      end

      def carve_include_choice(name, path, states = nil)
        return unless @carve_key

        states ||= LayoutReport.candidates(self, name, path).to_h { |candidate| [candidate, IncludeEdges.state(candidate)] }
        carve_layout_report(@carve_document).include_choice(name, path, states)
      end

      def carve_inclusion(path, partial, seen = nil)
        # LiquidRenderer can wrap the same parsed template in several files.
        template = partial.instance_variable_get(:@template) || partial
        @carve_templates ||= {}.compare_by_identity
        state = @carve_templates.fetch(template) { @carve_templates[template] = seen || IncludeEdges.state(path) }
        carve_layout_report(@carve_document).inclusion(path, state) if @carve_key
      end

      def carve_require_writer(writer)
        regenerator.carve_pending[writer] = true
        return unless @carve_skipped.key?(writer)

        payload = @carve_skipped.delete(writer)
        @carve_replay << [writer, payload] if writer.output.nil?
      end

      def carve_before_hooks(document)
        if @carve_candidate.equal?(document)
          @carve_original.before_hooks
          if carve_rendering?(document)
            @carve_initial.before_hooks
            @carve_effective.before_hooks unless @carve_initial.equal?(@carve_effective)
          end
          if document.respond_to?(:renderer) && !document.renderer.layouts.equal?(layouts)
            @carve_renderer_map = document.renderer.layouts
            map = @carve_renderer_map
            map.extend(ReaderMap) if map.instance_of?(Hash) && !map.frozen? && !map.is_a?(ReaderMap)
            if map.is_a?(ReaderMap) && !map.frozen?
              map.carve_reads = ReaderMap::Reads.new
              map.carve_writes = Set.new
            end
          end
          @carve_before = @carve_signature ||= carve_layout_signature
          layouts.extend(ReaderMap) if layouts.instance_of?(Hash) && !layouts.frozen? && !layouts.is_a?(ReaderMap)
          @carve_observed_map = layouts
          @carve_reads = ReaderMap::Reads.new
          @carve_writes = Set.new
          if layouts.respond_to?(:carve_reads=) && !layouts.frozen?
            layouts.carve_reads = @carve_reads
            layouts.carve_writes = @carve_writes
          end
        end
      end

      def carve_fresh_reader(map, rules)
        return unless @carve_before && @carve_key

        map.carve_reads = ReaderMap::Reads.new
        map.carve_writes = Set.new
        (@carve_fresh ||= []) << [map, rules]
      end

      def carve_enumerated_keys
        @carve_before.keys
      end

      def carve_enumerated?
        @carve_reads.enumerated
      end

      def carve_dependency(key, path)
        return unless @carve_external && key

        path = @carve_external.normalize(path)
        key = @carve_external.normalize(key)
        return unless key && path
        if @carve_keys&.include?(key)
          carve_layout_report(@carve_document).dependency(path)
        else
          @carve_external.register(key, path, probe: !@carve_other_document)
          if @carve_post_render && !@carve_replaying
            carve_graph.late_registration(key, path)
            carve_replay_writers unless @carve_replay.empty?
          end
        end
      end

      def carve_layout_report(page)
        @carve_reports ||= {}.compare_by_identity
        @carve_reports[page] ||= LayoutReport.new(@carve_requested, self, @carve_external, @carve_key)
      end

      def carve_written(page)
        return unless incremental? && @carve_reports

        return if @carve_written[page]

        @carve_written[page] = true
        # A permalink can pass to another source and later return. Only the
        # most recent writer may accept its snapshot at this path.
        @carve_writers ||= OutputWriters.new(regenerator.metadata)
        report = @carve_reports.delete(page)
        @carve_writers.replace(page, report, dest)
      end

      def carve_unwritten(report, key)
        @carve_unwritten[key] = report
      end

      def carve_finish_writes
        @carve_unwritten&.each_value { |report| report.unwritten(self) }
        @carve_unwritten = nil
      end

      def carve_file_state(path)
        @carve_files.fetch(path) { @carve_files[path] = IncludeEdges.state(path) }
      end

      def process
        regenerator.disabled?
        regenerator.carve_pending.clear
        unless incremental?
          @carve_failed ||= Set.new
          @carve_failed.add(IncludeEdges.resolve(dest))
          return super
        end

        @carve_templates = @carve_settings = @carve_live = @carve_configured = nil
        @carve_external = BuildDependencies.new(regenerator)
        destination = IncludeEdges.resolve(dest)
        @carve_failed ||= Set.new
        @carve_retry = @carve_incomplete || @carve_failed.include?(destination)
        @carve_failed.add(destination)
        @carve_incomplete = true
        super.tap do
          @carve_failed.delete(destination)
          @carve_incomplete = false
        end
      ensure
        @carve_external = nil
        @carve_retry = false
      end

      # Only decide freshness at render time. The write pass must use the
      # same decision even after reconciliation advances the snapshots.
      def render_regenerated(document, payload)
        return super if regenerator.disabled?

        carve_track_render(document, payload) { super }
        return if @carve_replaying || @carve_replay.empty?

        carve_replay_writers
      end

      def carve_track_render(document, payload)
        @carve_external.before_documents
        carve_graph
        unless @carve_original
          @carve_original_map = layouts
          @carve_original_rules = layouts.instance_variable_get(:@carve_layout_filter)
          @carve_original = @carve_selection = LayoutSelection.new(self, layouts)
        end
        source_key = document.is_a?(Document) ? document.path : in_source_dir(document.relative_path)
        regenerator.carve_pending[document] = true if carve_graph.producer?(source_key, document)
        @carve_candidate = document
        converter = Array(converters).grep(Jekyll::Carve::Converter).find { |item| item.matches(document.extname) }
        @carve_other_document = !converter
        @carve_shown = []
        return yield unless converter

        @carve_document = document
        @carve_reader_filter = IncludeEdges.layout_filter(self)
        @carve_key = converter.include_edges_key(document)
        @carve_keys = [@carve_key, in_source_dir(document.relative_path)]
        if document.is_a?(Page) && document.path.is_a?(String) && !document.path.include?("\0")
          @carve_keys << in_source_dir(document.path)
          @carve_keys << in_source_dir(config["collections_dir"], document.path) if document.data["collection"]
        end
        requested = document.data["layout"]
        @carve_requested = String.new(requested.to_s) unless requested.nil?
        @carve_raw = LayoutSelection.key(requested)
        initial = document.respond_to?(:renderer) ? document.renderer.layouts : layouts
        @carve_effective = @carve_selection ||= LayoutSelection.new(self, layouts)
        @carve_initial = initial.equal?(layouts) ? @carve_effective : LayoutSelection.new(self, initial)
        regenerator.check_carve_output(document, @carve_key)
        yield
      ensure
        before_layouts = @carve_before
        if @carve_observed_map&.respond_to?(:carve_reads=) && !@carve_observed_map.frozen?
          @carve_observed_map.carve_reads = nil
          @carve_observed_map.carve_writes = nil
        end
        if @carve_other_document && before_layouts && document.output
          regenerator.record_carve_excerpts(document, source_key, @carve_shown)
        end
        report = @carve_reports[document] if before_layouts && document.output && @carve_key
        report&.hook_inputs(self)
        @carve_fresh&.each do |fresh, rules|
          report&.fresh_reader(self, fresh.carve_reads, rules)
          fresh.carve_reads = fresh.carve_writes = nil unless fresh.frozen?
        end
        @carve_fresh = nil
        @carve_renderer_inputs = {}
        if @carve_renderer_map
          map = @carve_renderer_map
          report&.renderer_inputs(self, map)
          if map.is_a?(ReaderMap) && map.carve_reads
            map.carve_reads.to_a.each do |name|
              layout = map[name]
              @carve_reads.merge(@carve_aliases.fetch(layout.object_id, [])) if layout
            end
          end
          @carve_renderer_inputs = carve_supplier_renderer(map) unless @carve_key
          map.carve_reads = map.carve_writes = nil if map.is_a?(ReaderMap) && !map.frozen?
          @carve_renderer_map = nil
        end
        mutated = carve_record_mutations(source_key) if before_layouts && document.output
        @carve_observed_map = nil
        if document.output && @carve_graph
          @carve_graph.rendered(@carve_key, document)
          if mutated
            @carve_graph.after_render
          end
        end
        if @carve_candidate && !before_layouts
          document.extend(DeferredOutput) unless document.is_a?(DeferredOutput)
          @carve_skipped[document] = payload
        end
        @carve_candidate = @carve_before = nil
        @carve_other_document = @carve_keys = nil
        @carve_document = @carve_initial = @carve_requested = @carve_key = nil
      end

      def carve_replay_writers
        @carve_replayed = @carve_replaying = true
        render_regenerated(*@carve_replay.shift) until @carve_replay.empty?
      ensure
        @carve_replaying = false
      end

      def carve_record_mutations(source)
        names = @carve_reads | @carve_writes
        unless @carve_observed_map.equal?(layouts) && layouts.is_a?(ReaderMap) && !layouts.frozen?
          names.merge(@carve_before.keys).merge(layouts.keys)
        end
        names.to_a.each do |name|
          prior = @carve_before[name]
          next unless prior && layouts[name].object_id == prior.first
          next if prior.eql?(carve_layout_identity(layouts[name]))

          names.merge(@carve_aliases.fetch(prior.first))
        end
        @carve_supplier_keys = @carve_before.keys.map { |name| LayoutSelection.key(name) } if @carve_reads.enumerated
        changed = names.select { |name| carve_update_identity(name) }
        changed |= @carve_writes.to_a
        if changed.empty?
          if !@carve_key
            carve_save_supplier(source, [])
          else
            regenerator.metadata.dig(source, "carve_suppliers")&.delete(@carve_root) unless @carve_supplier_records.key?(source)
          end
          return false
        end

        carve_save_supplier(source, changed)
        @carve_selection = @carve_original.dup if @carve_selection.equal?(@carve_original)
        @carve_selection.refresh(layouts, changed)
        changed.each { |name| @carve_producers[name] = String.new(source) }
        true
      end

      def carve_save_supplier(source, changed)
        # Store only direct inputs of this producer, including alias chains.
        regenerator.add(source) if !regenerator.metadata.key?(source) && File.file?(source)
        entry = regenerator.metadata[source]
        inputs = @carve_reads.filter_map { |name| @carve_producers[name] }.uniq
        if entry
          local = @carve_reports[@carve_document]&.rules&.keys || []
          records = (entry["carve_suppliers"] ||= {})
          if !@carve_key && @carve_reads.enumerated
            enumerated = @carve_supplier_keys
          end
          siblings = (@carve_supplier_records[source] ||= [])
          records[@carve_root] = siblings
          siblings << {
            "source" => carve_file_state(source), "inputs" => inputs,
            "lookups" => @carve_key ? {} : carve_supplier_lookups,
            "renderer" => @carve_renderer_inputs,
            "enumerated" => enumerated,
            "names" => carve_supplier_names(changed - local),
            "local" => carve_supplier_names(changed & local)
          }
        end
        true
      end

      def carve_supplier_names(names)
        return if names.any? { |name| !name.nil? && LayoutSelection.key(name).nil? }

        names.map { |name| LayoutSelection.key(name) }
      end

      def carve_supplier_renderer(map)
        return unless map.is_a?(ReaderMap) && !map.frozen? && map.carve_reads && !map.carve_reads.enumerated

        keys = carve_supplier_names(map.carve_reads)
        LayoutSelection.new(self, map).inputs(keys) if keys
      end

      def carve_supplier_lookups
        return unless @carve_observed_map.equal?(layouts) && layouts.is_a?(ReaderMap) && !layouts.frozen?
        return if @carve_reads.any? { |name| !name.nil? && LayoutSelection.key(name).nil? }

        names = @carve_reads.map { |name| LayoutSelection.key(name) }
        @carve_selection.inputs(names)
      end

      def carve_fingerprint(layout)
        identity = carve_layout_identity(layout)
        cached = @carve_fingerprints[layout]
        return cached.last if cached && cached.first.eql?(identity)

        state = LayoutSelection.state(layout)
        @carve_fingerprints[layout] = [identity, state]
        state
      end

      def carve_layout_signature
        @carve_aliases = Hash.new { |aliases, id| aliases[id] = Set.new }
        layouts.each { |name, layout| @carve_aliases[layout.object_id].add(name) }
        layouts.transform_values { |layout| carve_layout_identity(layout) }
      end

      def carve_update_identity(name)
        prior = @carve_signature[name]
        identity = carve_layout_identity(layouts[name]) if layouts.key?(name)
        return false if prior.eql?(identity)

        @carve_aliases[prior.first].delete(name) if prior
        if identity
          @carve_aliases[identity.first].add(name)
          @carve_signature[name] = identity
        else
          @carve_signature.delete(name)
        end
        true
      end

      def carve_layout_identity(layout)
        data = layout.data if layout.respond_to?(:data)
        content = layout.content if layout.respond_to?(:content)
        [layout.object_id, carve_data_identity(data), content.hash, LayoutSelection.key(data && data["layout"])]
      end

      def carve_data_identity(data)
        Marshal.dump(data).hash
      rescue TypeError, ArgumentError
        data.hash
      end

      def carve_local_layout?(name)
        return true if @carve_writes&.include?(name)

        @carve_before && !@carve_before[name].eql?(layouts.key?(name) ? carve_layout_identity(layouts.fetch(name)) : nil)
      end

      def carve_hook_inputs
        return unless @carve_observed_map.equal?(layouts)
        return if @carve_observed_map.frozen? || !@carve_observed_map.is_a?(ReaderMap)

        names = @carve_reads.to_a
        return if names.any? { |name| !name.nil? && LayoutSelection.key(name).nil? }

        carve_layout_inputs(names.map { |name| LayoutSelection.key(name) })
      end

      def carve_layout_producers(name)
        Array(@carve_producers[name])
      end

      def carve_retry?
        @carve_retry
      end
    end
  end
end


Jekyll::Hooks.register :site, :post_render, priority: 1000 do |site|
  site.carve_post_render!
end
