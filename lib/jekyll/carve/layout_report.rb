# frozen_string_literal: true

require "digest/sha2"

module Jekyll
  module Carve
    # Keep the filter for missing entries with the map that the reader
    # returned. Hash#replace otherwise leaves the old map's attributes intact.
    module ReaderMap
      class Reads < Set
        attr_accessor :enumerated
      end

      attr_accessor :carve_reads, :carve_writes

      %i[keys values each each_pair each_key each_value map find
         to_a to_h size length empty? value? has_value? any? all? none? one?
         key rassoc invert flatten compact transform_keys transform_values except].each do |method|
        define_method(method) do |*args, &block|
          if @carve_reads
            @carve_reads.enumerated = true
            @carve_reads.merge(Hash.instance_method(:keys).bind_call(self))
          end
          super(*args, &block)
        end
      end

      def to_proc
        return super unless @carve_reads

        ->(name) { self[name] }
      end

      def delete(name, &block)
        @carve_reads&.add(name) unless @carve_writes&.include?(name)
        @carve_writes&.add(name)
        super
      end

      def []=(name, value)
        @carve_writes&.add(name)
        super
      end

      alias store []=

      %i[clear shift delete_if keep_if reject! select! filter! compact! transform_keys! transform_values!].each do |method|
        define_method(method) do |*args, &block|
          @carve_writes&.merge(keys)
          super(*args, &block).tap { @carve_writes&.merge(keys) }
        end
      end

      %i[[] fetch dig key? has_key? include? member? assoc].each do |method|
        define_method(method) do |name, *rest, &block|
          @carve_reads&.add(name) unless @carve_writes&.include?(name)
          super(name, *rest, &block)
        end
      end

      %i[values_at fetch_values slice].each do |method|
        define_method(method) do |*names, &block|
          @carve_reads&.merge(names.reject { |name| @carve_writes&.include?(name) })
          super(*names, &block)
        end
      end

      def dup
        super.extend(ReaderMap).tap { |copy| copy.carve_writes = @carve_writes&.dup }
      end

      def initialize_clone(original, **options)
        super
        @carve_writes = @carve_writes&.dup
      end

      def replace(other)
        @carve_writes&.merge(keys | other.keys)
        super.tap { @carve_layout_filter = other.instance_variable_get(:@carve_layout_filter) }
      end

      def merge!(*maps, &block)
        maps.each do |map|
          @carve_reads&.merge(map.keys.reject { |key| @carve_writes.include?(key) }) if block
          @carve_writes&.merge(map.keys)
        end
        filters = [@carve_layout_filter] + maps.filter_map { |map| map.instance_variable_get(:@carve_layout_filter) }
        rules = filters.flatten.compact.uniq
        super.tap { @carve_layout_filter = rules.empty? ? nil : rules }
      end
      alias update merge!

      def merge(*maps, &block)
        dup.merge!(*maps, &block)
      end

      def select(&block)
        return super unless block

        keys if @carve_reads
        retain_filter(super)
      end
      alias filter select

      def reject(&block)
        return super unless block

        keys if @carve_reads
        retain_filter(super)
      end

      private

      def retain_filter(selected)
        selected.extend(ReaderMap)
        selected.instance_variable_set(:@carve_layout_filter, @carve_layout_filter)
        selected
      end
    end

    # Freeze reader choices before document hooks mutate the layout objects.
    class LayoutSelection
      def initialize(site, layouts)
        @site = site
        @layouts = layouts
        @choices = {}
      end

      # A skipped document only needs its previous keys. Preserve the map
      # for names first supplied by a hook only when rendering actually runs.
      def before_hooks
        @layouts.each { |name, layout| @choices[name] = choice(@site, layout) unless @choices.key?(name) }
        @layouts = {}
      end

      def initialize_copy(original)
        super
        @choices = @choices.dup
      end

      def refresh(layouts, names)
        names.each { |name| @choices[name] = layouts.key?(name) ? choice(@site, layouts[name]) : nil }
      end

      def choice(site, layout)
        return { "value" => layout } unless layout

        file = layout.instance_variable_get(:@carve_read_state)
        unless file
          path = layout.path if layout.respond_to?(:path)
          path = String.new(File.path(path)) if path
          file = [path, path && site.carve_file_state(path)]
        end
        parent = layout.data["layout"] if layout.respond_to?(:data)
        # Jekyll loads metadata before configured plugins. Store only
        # built-in types and distinguish unsupported keys from no parent.
        { "file" => file, "state" => site.carve_fingerprint(layout), "parent" => self.class.key(parent), "has_parent" => !parent.nil? }
      end

      # Never deserialize plugin data or store plugin classes in metadata.
      def self.state(layout)
        data = layout.data if layout.respond_to?(:data)
        content = layout.content if layout.respond_to?(:content)
        Digest::SHA256.digest(Marshal.dump([data, content]))
      rescue TypeError, ArgumentError
        nil
      end

      def inputs(names)
        names.to_h do |name|
          state = @choices.fetch(name) { @choices[name] = @layouts.key?(name) ? choice(@site, @layouts[name]) : nil }
          [name, state]
        end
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
        @writable = Set.new
        @edges = {}
        @known = {}
        @metadata_keys = {}
      end

      def before_documents
        @initial ||= @edges.transform_values { |targets| targets.keys.sort }
      end

      def initial(key)
        @initial.fetch(key, [])
      end

      def normalize(path)
        key = path.respond_to?(:to_path) ? path.to_path : path
        return unless key.is_a?(String)

        key = String.new(key) unless key.instance_of?(String)
        @metadata_keys[key] = path unless path.instance_of?(String)
        key
      end

      def coverage(paths)
        graph = @regenerator.site.carve_graph
        paths.each_with_object({}) do |path, known|
          known[path] = graph.paths(path)
        end
      end

      def register(source, target, probe:)
        targets = (@edges[source] ||= {})
        targets[target] = true
        @known[target] = IncludeEdges.state(target) if probe && !@known.key?(target)
      end

      def rendered(key, dependencies, files, page)
        @writable.add(key) if !page.is_a?(Document) || page.write?
        active = (@active[key] ||= {})
        active.merge!(dependencies).merge!(files)
      end

      def observations(root, direct, files)
        states = direct.merge(files)
        @edges[root]&.each_key { |path| states[path] = observed(root, path) unless states.key?(path) }
        inputs = states.except(*files.keys)
        pending = states.keys
        seen = Set.new
        until pending.empty?
          key = pending.pop
          next unless seen.add?(key)

          covered = @writable.include?(key) || @regenerator.site.carve_graph.covered?(key)
          edges = covered ? @edges.fetch(key, {}).keys : targets(key)
          edges.each do |path|
            next if path == root || states.key?(path)

            states[path] = observed(key, path)
            pending << path
          end
        end
        [inputs, states.except(*files.keys, *inputs.keys)]
      end

      private

      def targets(key)
        registered = @edges.fetch(key, {}).keys
        return registered | @active[key].keys if @active.key?(key)

        # A skipped dependency registered its own edges in an earlier build.
        entry = @regenerator.metadata[@metadata_keys.fetch(key, key)] || @regenerator.metadata[key]
        return registered unless entry

        watched = entry.fetch(IncludeEdges::WATCH, {}).keys
        prior = entry["deps"].filter_map do |path|
          normalize(path)
        end
        registered | prior | watched
      end

      def observed(key, path)
        return @active[key][path] if @active[key]&.key?(path)

        @known.fetch(path) { @known[path] = IncludeEdges.state(path) }
      end
    end

    # Metadata must load before plugins, so check the built-in representation
    # at both read boundaries instead of serializing plugin classes.
    module OutputSnapshot
      MAPS = %w[includes indirect renderer layouts layout_files registrations
                upstream resolutions later_readers].freeze

      def self.valid?(record)
        record.is_a?(Hash) && record["destination"].is_a?(String) &&
          record.key?("source") && [true, false].include?(record["safe"]) &&
          (record["layout_reads"].nil? || LayoutReads.valid?(record["layout_reads"])) &&
          enumeration?(record) && record.key?("filter") && (record["filter"].nil? || filter?(record["filter"])) &&
          MAPS.all? { |field| record[field].is_a?(Hash) } &&
          requested?(record) && selections?(record["renderer"]) && selections?(record["layouts"]) &&
          coverage?(record) && paths?(record["producers"]) && resolutions?(record["resolutions"]) &&
          readers?(record["later_readers"]) &&
          %w[includes indirect layout_files].all? { |field| paths?(record[field].keys) }
      end

      # What an output was rendered with. Settings a hook changed stay a list, which
      # matches no later build: only the hook knows what it sets then.
      def self.settings(used, configured)
        used == [configured] ? configured : used
      end

      def self.requested?(record)
        return false unless record.key?("requested") && record.key?("raw")

        name = record["requested"]
        name.nil? || name == "none" || (name.is_a?(String) && record["renderer"].key?(name))
      end

      def self.enumeration?(record)
        return false unless record.key?("enumerated")

        names = record["enumerated"]
        names.nil? || layout_keys?(names)
      end

      def self.layout_keys?(names)
        names.is_a?(Array) && names.all? { |name| name.nil? || !LayoutSelection.key(name).nil? }
      end

      def self.filter?(filter)
        filter.is_a?(Hash) && filter["source"].is_a?(String) &&
          %w[include exclude].all? do |name|
            values = filter[name]
            values.is_a?(Array) && values.all? { |value| value.is_a?(String) || value.is_a?(Regexp) }
          end
      end

      def self.coverage?(record)
        upstream = record["upstream"]
        inputs = record["includes"].keys | record["indirect"].keys | record["layout_files"].keys
        registrations = record["registrations"]
        return false unless paths?(record["registered"]) && registrations.size == inputs.size

        upstream.size == inputs.size && inputs.all? do |path|
          paths?(registrations[path]) && upstream.key?(path) && (upstream[path].nil? || paths?(upstream[path]))
        end
      end

      def self.selections?(choices)
        choices.values.all? { |value| value.nil? || value == { "value" => nil } || value == { "value" => false } || (value.is_a?(Hash) && value["state"].is_a?(String)) }
      end

      def self.paths?(values)
        values.is_a?(Array) && values.all? { |path| path.is_a?(String) && !path.include?("\0") }
      end

      def self.resolutions?(records)
        records.all? do |name, pair|
          pair.is_a?(Array) && pair.size == 2 && paths?([name, pair.first]) && paths?(pair.last)
        end
      end

      def self.valid_rules?(rules)
        return filter?(rules) unless rules.is_a?(Array)

        !rules.empty? && rules.all? { |rule| filter?(rule) }
      end

      def self.readers?(records)
        records.all? do |name, pair|
          name.is_a?(String) && IncludeEdges.layout_key?(name) && pair.is_a?(Array) &&
            pair.size == 2 && pair.last.is_a?(Array) && valid_rules?(pair.first)
        end
      end
    end

    # A report belongs to one render. Record actual objects as Jekyll visits
    # them, so the renderer owns cycle detection and parent resolution.
    class LayoutReport
      attr_reader :rules, :files, :inputs, :initial, :requested

      def initialize(requested, site, external, key)
        @key = key
        @settings = @configured = site.carve_settings
        @rendered_with = []
        @external = external
        @requested = requested
        @reader = site.carve_reader_filter
        @original_rules = site.carve_original_rules
        @safe = site.safe
        @collections_dir = site.config["collections_dir"].to_s
        @producers = []
        @raw = site.carve_raw_request
        @rules = {}
        @files = {}
        @inputs = {}
        @initial = requested && requested != "none" ? site.carve_initial_inputs([requested]) : {}
        @incomplete = !requested.nil? && @raw.nil?
        @data_choice = site.carve_initial_inputs([@raw]) unless @incomplete
        @later_readers = {}
        @resolutions = {}
        @dependencies = {}
      end

      def rendered_with(settings)
        @rendered_with |= [settings]
        @settings = OutputSnapshot.settings(@rendered_with, @configured)
      end

      def liquid_data(site)
        @liquid_data = true
        @producers |= site.carve_layout_producers(@raw) if @data_choice
        @initial.merge!(@data_choice) if @data_choice
      end

      def include_choice(name, path, states)
        @resolutions[String.new(name)] = [path, states.keys]
        @dependencies.merge!(states)
      end

      def self.candidates(site, name, path)
        paths = site.includes_load_paths.map { |dir| Jekyll::PathManager.join(dir, name) }
        index = paths.index(path)
        index ? paths.take(index) : []
      end

      def self.relative_base(page)
        path = page.data["path"]
        [path.is_a?(String) ? String.new(path) : nil, !!page.data["collection"]]
      end

      def self.custom_map?(map)
        !map.default_proc.nil? || !map.default.nil? || map.compare_by_identity?
      end

      def self.resolution_changed?(site, snapshot, page)
        return true if custom_map?(site.layouts) || (page.respond_to?(:renderer) && custom_map?(page.renderer.layouts))
        return true if snapshot["enumerated"] && !snapshot["enumerated"].eql?(site.layouts.keys)
        return true unless snapshot["relative_base"] == relative_base(page)
        return true if snapshot["collections_dir"] != site.config["collections_dir"].to_s
        return true if snapshot["safe"] != site.safe
        return true if snapshot.fetch("later_readers", {}).any? do |name, (rules, prior)|
          reader_files(site, name, rules) != prior
        end
        return true if snapshot.fetch("layout_reads", []).any? { |record| !LayoutReads.current?(record) }
        return true if snapshot["filter"] && snapshot["filter"] != IncludeEdges.layout_filter(site)
        return true if snapshot.fetch("registrations", {}).any? { |key, inputs| site.carve_registrations(key) != inputs }

        snapshot.fetch("resolutions", {}).any? do |name, (path, prior)|
          paths = site.includes_load_paths.map { |dir| Jekyll::PathManager.join(dir, name) }
          paths.take(prior.size + 1) != prior + [path]
        end
      end

      def dependency(path)
        @dependencies[path] = IncludeEdges.state(path) unless @dependencies.key?(path) || @files.key?(path)
      end

      def inclusion(path, state)
        @dependencies[path] = state
      end

      def stage(entry, output, page)
        @incomplete = true if self.class.custom_map?(page.site.layouts)
        @incomplete = true if page.respond_to?(:renderer) && self.class.custom_map?(page.renderer.layouts)
        @relative_base = self.class.relative_base(page)
        @external.rendered(@key, @dependencies, @files, page)
        @entry = entry
        @output = output
        page.site.carve_unwritten(self, @key) if page.is_a?(Document) && !page.write?
      end

      def written(page)
        return unless @entry

        path = IncludeEdges.output_path(page)
        destination = IncludeEdges.resolve(page.site.dest)
        snapshots = (@entry[IncludeEdges::OUTPUTS] ||= {})
        snapshots[path] = if @incomplete || @output != path
                            { "destination" => destination }
                          else
                            snapshot(destination)
                          end
        @entry = nil
        snapshots
      end

      def unwritten(site)
        return unless @entry

        destination = IncludeEdges.resolve(site.dest)
        hidden = (@entry["carve_unwritten"] ||= {})
        hidden[destination] = @incomplete ? nil : snapshot(destination)
      end

      def snapshot(destination)
        direct, indirect = @external.observations(@key, @dependencies, @files)
        # A dropped include can still be the only way to observe a missing
        # layout from a later reader. Each destination settles it separately.
        Array(@entry[IncludeEdges::TIED]).each do |path|
          next if File.file?(path)
          direct[path] = @entry[IncludeEdges::WATCH][path] unless direct.key?(path)
        end
        paths = direct.keys | indirect.keys | @files.keys
        {
          "settings" => @settings, "layout_reads" => LayoutReads.snapshot(@entry),
          "relative_base" => @relative_base, "producers" => @producers, "collections_dir" => @collections_dir,
          "enumerated" => @enumerated, "safe" => @safe, "later_readers" => @later_readers,
          "filter" => @rules.empty? ? nil : @reader,
          "registrations" => paths.to_h { |path| [path, @external.initial(path)] },
          "destination" => destination, "registered" => @external.initial(@key),
          "raw" => @raw, "indirect" => indirect, "resolutions" => @resolutions,
          "source" => @entry["mtime"], "includes" => direct,
          "upstream" => @external.coverage(paths),
          "requested" => @requested, "renderer" => @initial, "local" => @local,
          "layouts" => @inputs, "layout_files" => @files
        }
      end

      # A hook may read a different set of layouts than the initial map.
      # Observe candidates even when the lookup currently has no match.
      def self.reader_files(site, name, rules)
        IncludeEdges.layout_dirs(site).flat_map do |dir|
          parent = File.dirname(File.join(dir, name))
          next [] unless File.directory?(parent)

          Dir.children(parent).sort.filter_map do |file|
            next unless File.basename(file, ".*") == File.basename(name)

            path = File.join(parent, file)
            next unless IncludeEdges.layout_entry?(rules, path.delete_prefix(dir))

            [path, IncludeEdges.state(path)]
          end
        end
      end

      def renderer_inputs(site, map)
        reads = map.carve_reads if map.is_a?(ReaderMap) && !map.frozen?
        if !reads || reads.enumerated || reads.any? { |name| !name.nil? && LayoutSelection.key(name).nil? }
          @incomplete = true
          return
        end
        @initial.merge!(site.carve_initial_inputs(reads.map { |name| LayoutSelection.key(name) }))
      end

      def fresh_reader(site, reads, rules)
        return unless reads

        @incomplete = true if reads.enumerated
        reads.each do |name|
          next unless name.is_a?(String) && IncludeEdges.layout_key?(name)

          @later_readers[String.new(name)] = [rules, self.class.reader_files(site, name, rules)]
        end
      end

      def hook_inputs(site)
        if site.carve_enumerated?
          @enumerated = site.carve_enumerated_keys.map { |name| LayoutSelection.key(name) }
          @incomplete = true if @enumerated.include?(nil)
        end
        inputs = site.carve_hook_inputs
        unless inputs
          @incomplete = true
          return
        end
        inputs.each do |key, choice|
          @inputs[key] = choice
          @producers |= site.carve_layout_producers(key)
        end
      end

      def request(site, map, name, first: false)
        return if name.nil?

        @name = LayoutSelection.key(first ? name.to_s : name)
        if @name.nil?
          @incomplete = true
          return
        end
        local = site.carve_local_layout?(@name)
        @producers |= site.carve_layout_producers(@name) unless local
        @rules[@name] = map.instance_variable_get(:@carve_layout_filter) ||
                        site.instance_variable_get(:@carve_layout_filter)
        rules = @rules[@name]
        distinct = !map.equal?(site.carve_original_map) || rules != @original_rules
        if rules && distinct && @name.is_a?(String) && IncludeEdges.layout_key?(@name)
          @later_readers[@name] = [rules, self.class.reader_files(site, @name, rules)]
        end
        if local && first && !(@liquid_data && @raw.eql?(@name))
          @local = @name
          @initial.merge!(site.carve_original_inputs([@name]))
        elsif first
          @initial.merge!(site.carve_initial_inputs([@name]))
        else
          @inputs.merge!(site.carve_layout_inputs([@name]))
        end
      end

      def use(site, layout)
        @rules[@name] = layout.instance_variable_get(:@carve_layout_filter) || @rules[@name] if @name
        path, seen = layout.instance_variable_get(:@carve_read_state)
        if path
          @files[path] = site.carve_layout_state(path, seen)
          canonical = layout.instance_variable_get(:@carve_reader_name)
          if canonical
            selection = site.carve_layout_inputs([canonical])
            @inputs.merge!(selection) if selection[canonical]&.fetch("file", nil) == [path, seen]
          end
        elsif layout.respond_to?(:path) && layout.path
          path = String.new(File.path(layout.path))
          @files[path] = site.carve_layout_state(path, IncludeEdges.state(path))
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

    # Jekyll 4.4 shares a parsed Liquid template between documents.
    # A later registration can see a newer file than the cached template.
    module CachedPartial
      def locate_include_file(context, file, safe)
        super.tap do |path|
          site = context.registers[:site]
          next if is_a?(Jekyll::Tags::IncludeRelativeTag)

          site.carve_include_choice(file, path) if path && site.incremental?
        end
      end

      def load_cached_partial(path, context)
        site = context.registers[:site]
        super.tap do |partial|
          next unless site.incremental?

          site.carve_inclusion(path, partial)
        end
      end
    end

    module CachedInclusion
      def render(context)
        if site.incremental?
          @carve_candidates ||= LayoutReport.candidates(site, name, path).to_h { |candidate| [candidate, IncludeEdges.state(candidate)] }
          site.carve_include_choice(name, path, @carve_candidates)
          @carve_state ||= [IncludeEdges.state(path)]
        end
        super.tap { site.carve_inclusion(path, @template, @carve_state.first) if @carve_state }
      end
    end

    module StaticOutput
      def write(dest)
        super.tap { |written| @site.carve_written(self) if written && @site.incremental? && dest == @site.dest }
      end
    end

    module LayoutUse
      # The renderer looks up Liquid data even for a document that opts
      # out of Liquid. Track that selection only when Liquid actually runs.
      def assign_layout_data!
        map = layouts
        reads = map.carve_reads if map.is_a?(ReaderMap) && !map.frozen?
        map.carve_reads = nil if reads
        super
      ensure
        map.carve_reads = reads if reads && !map.frozen?
      end

      def render_document
        if site.carve_rendering?(document) && site.regenerator.carve_reporting?(document) && document.render_with_liquid?
          site.carve_layout_report(document).liquid_data(site)
        end
        super
      end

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

Jekyll::StaticFile.prepend(Jekyll::Carve::StaticOutput)
Jekyll::Tags::IncludeTag.prepend(Jekyll::Carve::CachedPartial)
Jekyll::Inclusion.prepend(Jekyll::Carve::CachedInclusion) if defined?(Jekyll::Inclusion)
