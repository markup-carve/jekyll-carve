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
        @propagated = Set.new
        @producers = Set.new
        @previous = Set.new
        @excerpts = Set.new
        @suppliers = {}
        @local_suppliers = {}
        @prerequisites = {}
        @supplier_records = {}
        @selection = LayoutSelection.new(site, site.layouts)
        index_metadata(site)
        @changed = Set.new
        @covered = Set.new
        @paths = {}
        @owners = {}
        @writers = {}
        @document_paths = {}.compare_by_identity
        @sources = {}.compare_by_identity
        @converters = site.converters.grep(Jekyll::Carve::Converter)
        @tracked = {}
        @upstream = {}
        @checked = Set.new
        site.pages.each { |page| collect(site.in_source_dir(page.relative_path), page) }
        site.collections.each_value do |collection|
          collection.docs.each { |doc| collect(doc.path, doc) }
        end
        check_competing_writers unless @owners.empty? && @previous.empty? && @excerpts.empty?
        @tracked.each do |key, pairs|
          pairs.each do |snapshot, _|
            snapshot.fetch("upstream", {}).each do |source, prior|
              next if prior == paths(source)

              @changed.add(key)
              @stale.add(key)
            end
          end
        end
        @suppliers.each_value { |sources| @producers.merge(sources) } if @recheck_suppliers || !@changed.empty?
        replay_local_suppliers unless @local_suppliers.empty?
        expand_producers
        propagate(@changed.to_a)
      end

      # Use the final paths after document hooks. A retained file can outlive
      # the dependency observations that produced it.
      def retire_outputs
        @site.regenerator.metadata.each do |source, entry|
          current = @paths[source]
          entry[IncludeEdges::OUTPUTS]&.delete_if do |path, record|
            record.is_a?(Hash) && record["destination"] == @destination && !current&.include?(path)
          end
          entry["carve_unwritten"]&.delete(@destination) unless current&.empty?
          retire_excerpts(source, entry[IncludeEdges::EXCERPTS])
        end
      end

      def late_registration(key, path)
        ([key] + @consumers.fetch(key, [])).uniq.each do |source|
          @tracked[source]&.each do |snapshot, document|
            next if source != key && snapshot["upstream"].key?(path)

            @site.carve_require_writer(document)
            changed(source)
          end
        end
      end

      def producer?(key, document)
        return true if @producers.include?(key)

        @supplier_records.fetch(key, []).any? do |record|
          next true unless record["source"].eql?(@site.carve_file_state(key))
          next true if record["enumerated"] && !record["enumerated"].eql?(@site.layouts.keys)

          unless record["renderer"].empty?
            next true unless document.respond_to?(:renderer)

            renderer = LayoutSelection.new(@site, document.renderer.layouts)
            next true unless renderer.inputs(record["renderer"].keys).eql?(record["renderer"])
          end
          !@selection.inputs(record["lookups"].keys).eql?(record["lookups"])
        end
      end

      def paths(key)
        @paths[key]&.sort
      end

      def watch_moves
        @moves = {}.compare_by_identity
        @document_paths.each_key do |document|
          next unless document.respond_to?(:data) && document.data.instance_of?(Hash) && !document.data.frozen?

          document.data.extend(PermalinkWrites) unless document.data.is_a?(PermalinkWrites)
          document.data.carve_move = -> { @moves[document] = true }
        end
      end

      def check_moves
        @moves.each_key { |document| check_destination(document) }
        @moves.clear
      end

      def stop_watching_moves
        return unless @moves

        @document_paths.each_key do |document|
          next unless document.respond_to?(:data) && document.data.is_a?(PermalinkWrites)

          document.data.carve_move = nil unless document.data.frozen?
        end
        @moves = nil
      end

      def final_destinations
        @document_paths.each_key do |document|
          check_destination(document)
        end
      end

      def check_destination(document)
        rendered(@sources[document], document)
      end

      def rendered(key, document)
        old = @document_paths[document]
        return unless old

        current = IncludeEdges.output_path(probe(document), @site.dest)
        return if old == current

        @site.carve_require_writer(document)
        @writers[old].delete(document)
        @document_paths[document] = current
        competitors = (@writers[current] ||= {}.compare_by_identity)
        competitors.each_key { |writer| @site.carve_require_writer(writer) }
        competitors[document] = !key.nil?
        return unless key

        @paths[key].delete(old)
        @paths[key] << current
        changed(key)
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

      # All writers of a path with a stale excerpt rendered in this build. A record
      # that none of them renewed belongs to a page that left the path.
      def retire_excerpts(source, shown)
        renewed = @site.regenerator.carve_shown
        shown&.delete_if { |path, _| @excerpts.include?(path) && @writers.key?(path) && !renewed.include?([source, path]) }
      end

      def expand_producers
        pending = @producers.to_a
        visited = Set.new
        until pending.empty?
          source = pending.pop
          inputs = @prerequisites.fetch(source, []).dup
          @supplier_records.fetch(source, []).each do |record|
            record["names"].each do |name|
              next unless visited.add?(name)

              inputs.concat(@suppliers.fetch(name, []))
              inputs.concat(@local_suppliers.fetch(name, []))
            end
          end
          inputs.each { |path| pending << path if @producers.add?(path) }
        end
      end

      def index_supplier(source, record)
        unless record.is_a?(Hash) && OutputSnapshot.enumeration?(record) && OutputSnapshot.paths?(record["inputs"]) &&
               OutputSnapshot.layout_keys?(record["names"]) && OutputSnapshot.layout_keys?(record["local"]) &&
               record["renderer"].is_a?(Hash) && OutputSnapshot.selections?(record["renderer"]) &&
               record["lookups"].is_a?(Hash) && OutputSnapshot.selections?(record["lookups"])
          @producers.add(source)
          return
        end
        (@supplier_records[source] ||= []) << record
        (@prerequisites[source] ||= []).concat(record["inputs"])
        record["names"].each { |name| (@suppliers[name] ||= []) << source }
        record["local"].each { |name| (@local_suppliers[name] ||= []) << source }
      end

      def index_metadata(site)
        site.regenerator.metadata.each do |source, entry|
          records = entry["carve_suppliers"]
          if records.is_a?(Hash)
            active = records.key?(@destination) ? [records[@destination]] : records.values
            active.each do |siblings|
              if siblings.is_a?(Array) && !siblings.empty?
                siblings.each { |record| index_supplier(source, record) }
              else
                @producers.add(source)
              end
            end
          else
            @producers.add(source) unless records.nil?
            entry.delete("carve_suppliers")
          end
          entry.delete("carve_unwritten") unless entry["carve_unwritten"].is_a?(Hash)
          entry[IncludeEdges::EXCERPTS]&.each { |path, settings| @excerpts.add(path) if settings != site.carve_settings }
          outputs = entry[IncludeEdges::OUTPUTS]
          next if outputs.nil?

          if outputs.is_a?(Hash) && OutputSnapshot.paths?(outputs.keys)
            @previous.merge(outputs.keys)
          else
            entry.delete(IncludeEdges::OUTPUTS)
          end
        end
      end

      # Jekyll writes pages, static files and collection documents in order.
      # If a Carve source competes for a path, or a page there shows a Carve excerpt
      # with other settings, run all writers in that order.
      def check_competing_writers
        @site.each_site_file do |document|
          next if @document_paths.key?(document)

          path = IncludeEdges.output_path(probe(document), @site.dest)
          @document_paths[document] = path
          (@writers[path] ||= {}.compare_by_identity)[document] = false
          owner = @owners[path]
          next unless owner || @previous.include?(path) || @excerpts.include?(path)

          @stale.add(owner) if owner
          @site.regenerator.carve_pending[document] = true
        end
      end

      def probe(document)
        copy = document.clone(freeze: false)
        if document.is_a?(Page) || document.is_a?(Document)
          copy.instance_variable_set(:@url_placeholders, nil) if document.is_a?(Document)
          copy.instance_variable_set(:@renderer, nil) if document.instance_variable_get(:@renderer).is_a?(Jekyll::Renderer)
          copy.instance_variable_set(:@destination, nil) if [Page, Document].include?(document.method(:destination).owner)
        end
        copy
      end

      def collect(key, document)
        outputs = @site.regenerator.metadata.dig(key, IncludeEdges::OUTPUTS)
        return unless outputs || @converters.any? { |converter| converter.matches(document.extname) }

        # Do not memoize another document's destination before its hooks.
        copy = probe(document)
        @paths[key] ||= []
        if copy.is_a?(Document) && !copy.write?
          hidden = @site.regenerator.metadata.dig(key, "carve_unwritten", @destination)
          OutputSnapshot.valid?(hidden) ? track(key, document, hidden) : @changed.add(key)
          return
        end

        path = IncludeEdges.output_path(copy)
        if (previous = @owners[path])
          @stale.add(previous)
          @stale.add(key)
        end
        (@writers[path] ||= {}.compare_by_identity)[document] = true
        @sources[document] = key
        @owners[path] = key
        @document_paths[document] = path
        @paths[key] << path
        snapshot = outputs&.fetch(path, nil)
        # Rendered with other Carve settings, so it renders again like a new page.
        snapshot = nil if snapshot.is_a?(Hash) && snapshot["settings"] != @site.carve_settings
        requested = document.data["layout"]
        discover_local_suppliers(key, document, requested, snapshot) unless @local_suppliers.empty?
        if !@suppliers.empty? && !@recheck_suppliers
          @recheck_suppliers = !OutputSnapshot.valid?(snapshot) ||
            snapshot["requested"] != requested&.to_s || snapshot["source"] != @site.carve_file_state(key)&.at(2) ||
            supplier_inputs_changed?(snapshot, document) ||
            snapshot["layout_files"].any? { |file, prior| !@site.carve_file_state(file).eql?(prior) }
        end
        unless OutputSnapshot.valid?(snapshot) && snapshot["destination"] == @destination
          outputs&.each_value { |record| @producers.merge(record["producers"]) if OutputSnapshot.valid?(record) }
          @changed.add(key)
          return
        end

        @covered.add(key)
        track(key, document, snapshot)
      end

      def replay_local_suppliers
        needs_lookup = @paths.keys.any? do |key|
          records = @tracked[key]
          next true unless records

          records.any? do |snapshot, document|
            next false if snapshot["local"]

            @changed.include?(key) || snapshot["source"] != @site.carve_file_state(key)&.at(2) ||
              supplier_inputs_changed?(snapshot, document) || LayoutReport.resolution_changed?(@site, snapshot, document)
          end
        end
        @local_suppliers.each_value { |sources| @producers.merge(sources) } if needs_lookup
      end

      def discover_local_suppliers(key, document, requested, snapshot)
        initial = document.respond_to?(:renderer) ? document.renderer.layouts : @site.layouts
        name = requested&.to_s
        seen = Set.new
        valid = OutputSnapshot.valid?(snapshot)
        while name && seen.add?(name)
          local = valid && snapshot["local"] == name
          @producers.merge(@local_suppliers.fetch(name, []) - [key]) unless local
          break if local || !initial.key?(name)

          layout = initial[name]
          break unless layout.respond_to?(:data)

          name = layout.data["layout"]
          initial = @site.layouts
        end
      end

      def supplier_inputs_changed?(snapshot, document)
        initial = document.respond_to?(:renderer) ? document.renderer.layouts : @site.layouts
        renderer = initial.equal?(@site.layouts) ? @selection : LayoutSelection.new(@site, initial)
        [[renderer, snapshot["renderer"]], [@selection, snapshot["layouts"]]].any? do |selection, inputs|
          inputs.any? do |name, prior|
            current = selection.inputs([name])[name]
            next false if !current && (@suppliers.fetch(name, []) & snapshot["producers"]).any?

            !current.eql?(prior)
          end
        end
      end

      def track(key, document, snapshot)
        @producers.merge(snapshot["producers"])
        (@tracked[key] ||= []) << [snapshot, document]
        register(key, snapshot["includes"])
        register(key, snapshot["layout_files"])
        register(key, snapshot.fetch("indirect", {}))
        @changed.add(key) if snapshot["registered"] != @site.carve_registrations(key)
      end

      def register(key, observations)
        observations.each do |path, state|
          (@consumers[path] ||= []) << key
          (@upstream[key] ||= []) << path
          @changed.add(key) unless @site.carve_file_state(path).eql?(state)
        end
      end

      def selection_changed?(snapshot, document)
        return true if LayoutReport.resolution_changed?(@site, snapshot, document)

        requested = document.data["layout"]
        return true unless requested&.to_s == snapshot["requested"] && LayoutSelection.key(requested).eql?(snapshot["raw"])

        choices = snapshot["layouts"]
        return true unless @selection.inputs(choices.keys).eql?(choices)

        initial = snapshot["renderer"]
        layouts = document.respond_to?(:renderer) ? document.renderer.layouts : @site.layouts
        renderer = layouts.equal?(@site.layouts) ? @selection : LayoutSelection.new(@site, layouts)
        !@site.carve_renderer_inputs(snapshot, renderer).eql?(initial)
      end

      def propagate(pending)
        until pending.empty?
          key = pending.pop
          next unless @propagated.add?(key)

          @consumers[key]&.each do |consumer|
            @stale.add(consumer)
            @tracked[consumer]&.each { |_, document| @site.carve_require_writer(document) }
            pending << consumer
          end
        end
      end
    end
  end
end

module Jekyll
  module Carve
    class OutputWriters
      def initialize(metadata)
        @owners = {}
        metadata.each_value do |entry|
          outputs = entry[IncludeEdges::OUTPUTS]
          outputs&.each_key { |path| (@owners[path] ||= []) << outputs }
        end
      end

      def replace(page, report, dest)
        path = IncludeEdges.output_path(page, dest)
        @owners.delete(path)&.each { |outputs| outputs.delete(path) }
        outputs = report&.written(page)
        @owners[path] = [outputs] if outputs
      end
    end
  end
end
