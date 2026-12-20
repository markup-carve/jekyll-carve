# frozen_string_literal: true

require_relative "layout_report"

module Jekyll
  module Carve
    # Decides `Jekyll::Regenerator#modified?` for a path without recursion.
    #
    # Jekyll walks `deps` recursively with no visited set, so any cycle in the
    # incremental metadata raises SystemStackError. Carve includes can form one
    # (a mutual include, a Liquid `include_relative` closing it, a theme page
    # filed under the key of a source file), and cycles persist in
    # `.jekyll-metadata`, so edges cannot simply be refused at registration:
    # refusing `b -> a` would also leave `b` stale when `a` changes.
    #
    # The walk groups the reachable graph into strongly connected components
    # (iterative Tarjan), so a cycle is one unit: modified when any member's own
    # file changed or any dependency outside it is modified. Results match
    # Jekyll's on acyclic graphs, including which changed files are re-added.
    class DependencyWalk
      def initialize(regenerator)
        @regenerator = regenerator
        @index = {}
        @low = {}
        @stack = []
        @on_stack = {}
        @own_change = {}
        @watch_fired = {}
        @deps = {}
      end

      def modified?(root)
        enter(root)
        frames = [[root, 0]]
        frames = step(frames) until frames.empty?
        @regenerator.cache[root]
      end

      private

      def cache
        @regenerator.cache
      end

      def step(frames)
        node, position = frames.last
        dep = @deps[node][position]
        return finish(frames) if dep.nil?

        frames.last[1] += 1
        if cache[dep] && !@on_stack[dep]
          # Like Jekyll, stop at the first modified dependency: the rest stay
          # unvisited, so their changes are still pending if this build fails.
          frames.last[1] = @deps[node].size
        elsif !@index.key?(dep) && !cache.key?(dep)
          enter(dep)
          frames << [dep, 0]
        elsif @on_stack[dep]
          @low[node] = [@low[node], @index[dep]].min
        end
        frames
      end

      def finish(frames)
        node, = frames.pop
        parent, = frames.last
        @low[parent] = [@low[parent], @low[node]].min if parent
        settle(node) if @low[node] == @index[node]
        frames.last[1] = @deps[parent].size if parent && cache[node] && !@on_stack[node]
        frames
      end

      def enter(node)
        @index[node] = @low[node] = @index.size
        @stack << node
        @on_stack[node] = true
        entry = @regenerator.metadata[node]
        @deps[node] = entry ? entry["deps"].dup : []
        @own_change[node] = entry.nil? || !(File.exist?(node) && entry["mtime"].eql?(File.mtime(node)))
        @watch_fired[node] = entry && IncludeEdges.settle_watch(entry)
      end

      # Pop the component rooted at `node` and give every member one answer.
      def settle(node)
        members = Set.new
        loop do
          member = @stack.pop
          @on_stack.delete(member)
          members << member
          break if member == node
        end
        modified = members.any? do |member|
          @own_change[member] || @watch_fired[member] || outside_modified?(member, members)
        end
        members.each { |member| record(member, modified, members) }
      end

      def outside_modified?(member, members)
        @deps[member].any? { |dep| !members.include?(dep) && cache[dep] }
      end

      # Jekyll re-adds a changed file only when no dependency already answered
      # true; inside a cycle, the other members do not count, or a changed
      # member would never be re-added and would rebuild on every build.
      def record(member, modified, members)
        @regenerator.add(member) if @own_change[member] && !outside_modified?(member, members)
        cache[member] = modified
      end
    end

    # Keeps a Carve page's include edges from answering modified forever.
    #
    # Jekyll resets a page's `deps` only when the page file itself changes,
    # and a dependency whose file is gone answers modified on every check. So
    # when a Carve page renders, an include edge to a file that no longer
    # exists is turned into a watch under `carve_watch` (path to file state),
    # which fires when the file comes back or changes. Include edges are the
    # ones Carve registered (`carve_targets`), or for metadata written before
    # that list existed, edges to Carve files. Other edges (layouts, Liquid,
    # plugins) keep Jekyll's behavior, and edges to existing files are left
    # alone: they may also belong to another page generated from the same
    # source. An include that did not resolve is watched the same way. Jekyll
    # resets all of it when the page file itself changes.
    #
    # Each page (by output path) keeps the watched include paths its latest render
    # reported under `carve_owners`; once every page of the build rendered, a
    # watch no page of the source reports any more is retired. Watches made
    # here for gone edges (`carve_kept`) are never retired: the edge may also
    # be a layout Jekyll cannot register again.
    module IncludeEdges
      OUTPUTS = "carve_outputs"
      WATCH = "carve_watch"
      TARGETS = "carve_targets"
      GUESSED = "carve_guessed"
      OWNERS = "carve_owners"
      KEPT = "carve_kept"
      # Dropped watches kept for a layout tie, re-checked at each reconcile.
      TIED = "carve_tied"
      LAYOUTS = "carve_layouts"
      LAYOUT_DIRS = "carve_layout_dirs"
      LAYOUT_FILTERS = "carve_layout_filters"
      # The site settings `EntryFilter` reads, without a site.
      FilterSite = Struct.new(:source, :exclude, :include)

      module_function

      # A page whose own file changed is re-added as Jekyll does for an own
      # change (edges reset; every hook, Liquid and Carve register theirs
      # again during this render). Jekyll skips that when a dependency
      # answered modified first, and the page would rebuild once more.
      def forget(regenerator, key, &carve_file)
        entry = regenerator.metadata[key]
        return unless entry

        # Metadata written before `carve_targets` existed has no list; there
        # an edge to a Carve file is only guessed to be an include edge (it
        # may be a `.crv` layout), until a render records it.
        unless entry.key?(TARGETS)
          entry[GUESSED] = entry["deps"].select { |dep| carve_file&.call(dep) }
          entry[TARGETS] = []
        end
        # Watches from before ownership tracking have no known origin.
        if entry[WATCH].is_a?(Hash) && !entry.key?(OWNERS)
          entry[KEPT] = (entry[KEPT] || []) | entry[WATCH].keys
          entry[OWNERS] = {}
        end
        guessed = entry[GUESSED] || []
        gone, other = entry["deps"].reject { |dep| File.exist?(dep) }
                                   .partition { |dep| entry[TARGETS].include?(dep) || guessed.include?(dep) }
        if stale?(key, entry)
          # A gone edge nobody can register again (a deleted layout) is kept,
          # as Jekyll's own reset would have kept it on this path; one only
          # guessed to be an include stays watched. The render registers
          # again whatever include it still needs.
          regenerator.add(key)
          entry = regenerator.metadata[key]
          entry["deps"] |= other
          gone &= guessed
        else
          entry["deps"] -= gone
          entry[TARGETS] -= gone
          entry[GUESSED] = guessed - gone if entry.key?(GUESSED)
        end
        gone.each { |dep| (entry[WATCH] ||= {})[dep] = state(dep) }
        entry[KEPT] = (entry[KEPT] || []) | gone unless gone.empty?
        entry[TARGETS] ||= []
      end

      def record(regenerator, key, target, owner = nil)
        regenerator.add_dependency(key, target)
        entry = regenerator.respond_to?(:metadata) ? regenerator.metadata[key] : nil
        return unless entry && entry["deps"].include?(target)

        report(regenerator, key, owner, target)
        targets = (entry[TARGETS] ||= [])
        targets << target unless targets.include?(target)
        entry[GUESSED]&.delete(target)
      end

      def watch(regenerator, key, target, owner = nil)
        entry = regenerator.metadata[key]
        return if entry.nil? || regenerator.disabled?

        report(regenerator, key, owner, target)
        # An edge older metadata kept to this target would never settle. It
        # may be a deleted layout, so its watch is kept like `forget`'s.
        entry[KEPT] = (entry[KEPT] || []) | [target] if entry["deps"].delete(target)
        (entry[WATCH] ||= {})[target] = state(target)
      end

      def report(regenerator, key, owner, target)
        return unless owner && regenerator.respond_to?(:carve_reports)

        report = regenerator.carve_reports[[key, owner]]
        return unless report&.add?(target)

        owner.site.carve_layout_report(owner).dependency(target)
      end

      # After every page rendered, so the order of pages generated from one
      # source does not matter: retire each watch a page's previous render
      # reported, or one kept earlier for a layout tie, that no page of the
      # source reports any more. A page that left the build keeps its list:
      # its output may come back unrendered.
      # A watch on a layout file a page's last render requested is never
      # retired, as Jekyll cannot register a missing layout.
      def reconcile(regenerator)
        scans = {}
        regenerator.carve_reports.group_by { |(key, _), _| key }.each do |key, reports|
          entry = regenerator.metadata[key]
          retire(entry, reports, scans) if entry
        end
        regenerator.carve_reports.clear
      end

      def retire(entry, reports, scans)
        kept = entry[KEPT] || []
        owners = (entry[OWNERS] ||= {})
        layouts = (entry[LAYOUTS] ||= {})
        dir_map = (entry[LAYOUT_DIRS] ||= {})
        filters = (entry[LAYOUT_FILTERS] ||= {})
        site = reports.first[0][1].site
        dirs = layout_dirs(site)
        dropped = reports.flat_map do |(_, page), reported|
          output = output_path(page)
          report = site.carve_layout_report(page)
          layouts[output] = report.rules.keys.grep(String)
          report.stage(entry, output)
          dir_map[output] = dirs
          filters[output] = { "by_name" => report.rules }
          previous = Array(owners[output])
          owners[output] = reported.to_a - kept
          previous - owners[output]
        end
        watch = entry[WATCH]
        return unless watch.is_a?(Hash)

        protected = owners.values.flatten | kept
        dropped = (dropped.uniq | (Array(entry.delete(TIED)) & watch.keys)) - protected
        return if dropped.empty?

        requested = layouts.flat_map do |output, names|
          dirs = now(dir_map[output])
          filter = filters[output]
          by_name = filter && filter["by_name"]
          names.select { |name| layout_key?(name) }.map do |name|
            [[name], dirs, by_name ? by_name[name] : filter]
          end
        end
        above = links(site.source).first | (site.theme ? links(site.theme.root).first : [])
        through = layout_links(requested, scans) - above
        tied = dropped.select do |path|
          next true if linked_through?(path, through, above)

          candidates = hops(path)
          next true if requested.any? { |names, dirs, rules| names.any? && layout_hop?(candidates, names, dirs, rules) }

          watch.delete(path)
          false
        end
        entry[TIED] = tied unless tied.empty?
      end

      # A name `LayoutReader` could produce: relative, no `.`/`..` segment.
      def layout_key?(name)
        !name.empty? && !name.include?("\0") && !name.start_with?("/") && name.split("/", -1).none? { |part| part.empty? || part.match?(/\A\.\.?\z/) }
      end

      # Recorded layout directories plus where they lead now, as a skipped
      # output's link may have moved since; nil (never recorded) stays nil.
      def now(dirs)
        dirs&.flat_map { |dir| [dir, File.join(resolve(dir.chomp("/")), "")] }&.uniq
      end

      # What steers the requested layout files: every file or directory
      # link their paths pass through and the file they reach, each at its
      # real location. `scans` caches each lookup for one reconcile.
      def layout_links(requested, scans)
        requested.flat_map do |names, dirs, rules|
          Array(dirs).product(names).flat_map do |dir, name|
            scans[[dir, name, rules]] ||= layout_file_links(dir, name, rules)
          end
        end.uniq
      end

      # The directory links on the way count even while no layout file
      # exists: re-pointing one can bring the layout in.
      def layout_file_links(dir, name, rules = nil)
        base = File.join(dir, name)
        parent = File.dirname(base)
        stem = File.basename(base)
        sub = File.dirname(name)
        on_the_way = links(parent).first
        on_the_way + Dir.children(parent)
                        .select { |child| child.b.match?(/\A[^.].*\./mn) && child.split(".")[0..-2].join(".") == stem }
                        .select { |child| layout_entry?(rules, sub == "." ? child : File.join(sub, child)) }
                        .flat_map do |child|
                          found, reached = links(File.join(parent, child))
                          found + [reached]
                        end
      rescue SystemCallError, ArgumentError, EncodingError
        on_the_way || []
      end

      # A dropped include steers a layout when the layout leads through it
      # or both lead through one link; a plain file both merely reach is no
      # tie, as Jekyll's own mtime check covers it, and neither are the links
      # `above` the site source or theme root, which every path shares.
      def linked_through?(path, through, above = [])
        return false if through.empty?

        found, = links(path)
        _, parent = links(File.dirname(path))
        through.include?(File.join(parent, File.basename(path))) || (found - above).intersect?(through)
      end

      # The symlinks (files and directories) `path` passes through, each at
      # its real location, and the location it reaches, resolved component by
      # component in file system order (`..` after a link is its target's).
      def links(path)
        found = []
        parts = path.split("/")
        current = "/"
        until parts.empty?
          part = parts.shift
          next if part.empty? || part == "."
          next current = File.dirname(current) if part == ".."

          step = File.join(current, part)
          if File.symlink?(step) && found.size < 40
            found << step
            target = File.readlink(step)
            parts = target.split("/") + parts
            current = "/" if target.start_with?("/")
          else
            current = step
          end
        end
        [found, current]
      rescue SystemCallError, ArgumentError, EncodingError
        [[], path]
      end

      # The directories Jekyll reads layouts from, as written and resolved.
      # A theme's `_layouts` is named even while missing, so a layout created
      # there later keeps its watch, unless it leads out of the theme root,
      # which Jekyll refuses; and as `layouts_path` memoized it, which a
      # long-lived site keeps reading after the link moved.
      def layout_dirs(site)
        dirs = [site.in_source_dir(site.config["layouts_dir"])]
        if (theme = site.theme)
          own = Jekyll.sanitized_path(theme.root, "_layouts")
          dirs << own if resolve(own).start_with?(File.join(resolve(theme.root), ""))
          dirs << theme.layouts_path if theme.respond_to?(:layouts_path)
        end
        dirs.compact!
        (dirs | dirs.map { |dir| resolve(dir) }).map { |dir| File.join(dir, "") }
      end

      # A file Jekyll would read as a requested layout: under a layouts
      # directory, matching `**/*.*` and named as `LayoutReader#layout_name`
      # does, as written or at any hop of its symlinks, and read by the
      # layout reader (`layout_entry?`). A same-named file elsewhere is no
      # layout.
      def layout_file?(path, layouts, dirs, rules = nil)
        layout_hop?(hops(path), layouts, dirs, rules)
      end

      # Without recorded directories (metadata from before they were kept),
      # any path named like a requested layout counts, as it did then.
      def layout_hop?(candidates, layouts, dirs, rules = nil)
        candidates.any? do |candidate|
          next false unless File.basename(candidate).b.match?(/\A[^.].*\./mn)
          next layouts.any? { |name| candidate.split(".")[0..-2].join(".").end_with?("/#{name}") } if dirs.nil?

          dirs.any? do |dir|
            relative = candidate.delete_prefix(dir)
            candidate.start_with?(dir) && layouts.include?(relative.split(".")[0..-2].join(".")) &&
              layout_entry?(rules, relative)
          end
        rescue ArgumentError, EncodingError
          false
        end
      end

      # The settings a page's layout entries were filtered with, kept per
      # output like its layout directories; nil (not read) keeps watches.
      def layout_filter(site)
        { "source" => site.source.dup, "exclude" => Array(site.exclude).map(&:dup), "include" => Array(site.include).map(&:dup) }
      end

      # Whether `LayoutReader` can read `relative` (to a layouts directory)
      # under the recorded `rules`: no hidden directory (`Dir["**/*.*"]`),
      # then `EntryFilter`'s name rules, relative to the layouts directory
      # as the reader runs it. Rules that depend on the file system (a
      # symlinked subdirectory, a safe-mode link out of the source) are
      # left out: the layout can become readable, and only this watch would
      # notice. No rules recorded, or an error, counts as read.
      def layout_entry?(rules, relative)
        return true if rules.nil?
        return false if relative.split("/").any? { |part| part.start_with?(".") } || relative.end_with?(".")
        return true if directory_rule?(rules, relative)

        filter = Jekyll::EntryFilter.new(FilterSite.new(rules["source"], Array(rules["exclude"]), Array(rules["include"])))
        included = filter.included?(relative)
        return false if filter.excluded?(relative) && !included

        included || !(filter.special?(relative) || filter.backup?(relative))
      rescue StandardError
        true
      end

      # An `exclude` or `include` pattern ending in `/` matches the entry (or
      # its base name, for `include`) only while a directory of that name
      # exists under the source, which can change.
      def directory_rule?(rules, relative)
        patterns = Array(rules["exclude"]) + Array(rules["include"])
        [relative, File.basename(relative)].any? do |entry|
          as_directory = "#{File.join(rules["source"], entry)}/"
          patterns.any? { |pattern| pattern.is_a?(String) && File.join(rules["source"], pattern) == as_directory }
        end
      end

      # `path`, each link target along its symlinks, and where it all leads.
      def hops(path)
        found = [path]
        current = path
        while found.size < 40 && File.symlink?(current)
          link = File.readlink(current)
          current = link.start_with?("/") ? link : File.join(File.dirname(current), link)
          found << current
        end
        found | found.map { |hop| hop_form(hop) } | [resolve(path)]
      rescue SystemCallError, ArgumentError, EncodingError
        [path, resolve(path)]
      end

      # `path` with its parent resolved, the link itself kept.
      def hop_form(path)
        File.join(resolve(File.dirname(path)), File.basename(path))
      end

      # Where `path` leads through every symlink, dangling ones included, in
      # file system order (`..` after a link means its target's parent). A
      # link target is a literal path: no `~` expansion.
      def resolve(path, hops = 0)
        current = Pathname.new(path)
        while hops < 40
          return current.realpath.to_s if current.exist? && !current.symlink?
          return (Pathname.new(resolve(current.dirname.to_s, hops + 1)) + current.basename).to_s unless current.symlink?

          link = current.readlink
          current = link.absolute? ? link : Pathname.new(File.join(current.dirname.to_s, link.to_s))
          hops += 1
        end
        current.to_s
      rescue SystemCallError, ArgumentError, EncodingError
        path
      end

      # A page's output path, under the destination's real path so a
      # symlinked destination is the same output and another one is not.
      def output_path(page)
        dest = page.site.dest
        relative = page.destination(dest).delete_prefix(File.join(dest, ""))
        File.join(resolve(dest), relative)
      end

      # A resolved include whose directive path is not the file read (a
      # symlink) is watched under that path too, so re-pointing it rebuilds.
      def watch_alias(regenerator, key, target, resolved)
        entry = regenerator.metadata[key]
        return if entry.nil? || regenerator.disabled? || target == resolved

        (entry[WATCH] ||= {})[target] ||= state(target)
      end

      # A file no page renders (a fragment, a layout) is re-added only by a
      # dependency walk that reaches it; one that was deleted and re-created
      # would otherwise keep its old mtime and rebuild its user once more.
      def refresh(regenerator, target)
        entry = regenerator.metadata[target]
        regenerator.add(target) if entry && entry["deps"].empty? && stale?(target, entry)
      end

      def stale?(path, entry)
        File.exist?(path) && !entry["mtime"].eql?(File.mtime(path))
      end

      # The path itself (a symlink is not followed) and what it leads to, plus
      # readability: a chmod or a re-pointed link repairs a target without
      # touching the mtime of the other. The real path tells apart two links
      # to hard-linked copies, whose nested includes resolve differently.
      def state(path)
        link = File.lstat(path)
        target = File.exist?(path) ? File.stat(path) : nil
        real = target && File.realpath(path)
        [link.mtime, link.ino, target&.mtime, target&.ino, File.readable?(path), real]
      rescue SystemCallError
        nil
      end

      # Whether a watched path changed. The new state is recorded at once, so
      # a watch fires for one build even on a page that no longer renders.
      def settle_watch(entry)
        watch = entry[WATCH]
        return false unless watch.is_a?(Hash)

        fired = false
        watch.each do |path, seen|
          now = state(path)
          next if now.eql?(seen)

          watch[path] = now
          fired = true
        end
        fired
      end
    end

    # Routes Jekyll's recursive dependency check through DependencyWalk.
    # The entry filter settings as the layout reader uses them: a later
    # hook (`:post_read`, a generator) may still change `site.exclude`.
    module LayoutReadSnapshot
      def read
        return super unless site.incremental?

        filter = IncludeEdges.layout_filter(site)
        super.tap do |layouts|
          layouts.extend(ReaderMap)
          layouts.instance_variable_set(:@carve_layout_filter, filter)
          site.instance_variable_set(:@carve_layout_filter, filter)
          layouts.each do |name, layout|
            next if layout.instance_variable_defined?(:@carve_read_state)

            layout.instance_variable_set(:@carve_reader_name, String.new(name)) if name.is_a?(String)
            layout.instance_variable_set(:@carve_layout_filter, filter)
            layout.instance_variable_set(:@carve_read_state, [layout.path, IncludeEdges.state(layout.path)])
          end
        end
      end
    end

    # A failed process may have advanced metadata for any subset of the
    # site, even when no output was written. Retry through a complete pass
    # without rolling back plugin changes or already written files.
    module RetryBuild
      def render
        @carve_external ||= BuildDependencies.new(regenerator)
        @carve_files = {}
        @carve_reports = {}.compare_by_identity
        super
      end

      def carve_layout_inputs(names)
        @carve_effective.inputs(names)
      end

      def carve_initial_inputs(names)
        @carve_initial.inputs(names)
      end

      def carve_rendering?(page)
        @carve_document.equal?(page)
      end

      def carve_inclusion(path, partial)
        # LiquidRenderer can wrap the same parsed template in several files.
        template = partial.instance_variable_get(:@template) || partial
        @carve_templates ||= {}.compare_by_identity
        state = @carve_templates.fetch(template) { @carve_templates[template] = IncludeEdges.state(path) }
        carve_layout_report(@carve_document).inclusion(path, state) if @carve_key
      end

      def carve_before_hooks(document)
        return unless carve_rendering?(document)

        @carve_initial.before_hooks
        @carve_effective.before_hooks unless @carve_initial.equal?(@carve_effective)
      end

      def carve_dependency(key, path)
        return unless @carve_external && key

        path = path.to_path if path.respond_to?(:to_path)
        return unless path.is_a?(String)

        key = key.to_path if key.respond_to?(:to_path)
        if @carve_keys&.include?(key)
          carve_layout_report(@carve_document).dependency(path)
        else
          @carve_external.register(key, path, probe: !@carve_other_document)
        end
      end

      def carve_layout_report(page)
        @carve_reports ||= {}.compare_by_identity
        @carve_reports[page] ||= LayoutReport.new(@carve_requested, self, @carve_external, @carve_key)
      end

      def carve_written(page)
        @carve_reports&.delete(page)&.written(page)
      end

      def carve_file_state(path)
        @carve_files.fetch(path) { @carve_files[path] = IncludeEdges.state(path) }
      end

      def process
        regenerator.carve_pending.clear
        return super unless incremental?

        @carve_templates = nil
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
        unless regenerator.disabled?
          converter = Array(converters).grep(Jekyll::Carve::Converter).find { |item| item.matches(document.extname) }
          @carve_other_document = !converter
          return super unless converter

          @carve_document = document
          @carve_key = converter.include_edges_key(document)
          @carve_keys = [@carve_key, in_source_dir(document.relative_path)]
          if document.is_a?(Page) && document.path.is_a?(String) && !document.path.include?("\0")
            @carve_keys << in_source_dir(document.path)
            @carve_keys << in_source_dir(config["collections_dir"], document.path) if document.data["collection"]
          end
          requested = document.data["layout"]
          @carve_requested = String.new(requested.to_s) unless requested.nil?
          initial = document.respond_to?(:renderer) ? document.renderer.layouts : layouts
          @carve_effective = LayoutSelection.new(self, layouts)
          @carve_initial = initial.equal?(layouts) ? @carve_effective : LayoutSelection.new(self, initial)
          regenerator.check_carve_output(document, @carve_key)
        end
        super
      ensure
        @carve_other_document = @carve_keys = nil
        @carve_document = @carve_initial = @carve_requested = @carve_key = nil
      end

      def carve_retry?
        @carve_retry
      end
    end

    module CycleSafeRegenerator
      # A Carve page about to render settles its edges here, once per key and
      # build, before any render hook or Liquid registers edges.
      def regenerate?(document)
        result = super
        if document.is_a?(StaticFile) && site.carve_retry?
          # StaticFile also caches mtimes at whole-second precision.
          document.class.mtimes.delete(document.path)
          return true
        end
        return result if disabled? || !(document.is_a?(Page) || document.is_a?(Document))

        result ||= site.carve_retry? || carve_pending.key?(document)
        if result
          site.carve_before_hooks(document)
          forget_carve_edges(document)
        end
        result
      end

      # Jekyll replaces a source entry on an edit. Other destinations still
      # need the inputs of their last render, even across that replacement.
      def add(path)
        outputs = metadata.dig(path, IncludeEdges::OUTPUTS)
        super.tap { metadata[path][IncludeEdges::OUTPUTS] = outputs if outputs }
      end

      def carve_reporting?(document)
        Array(site.converters).grep(Jekyll::Carve::Converter).any? do |converter|
          carve_reports.key?([converter.include_edges_key(document), document])
        end
      end

      def check_carve_output(document, key)
        return unless key && (entry = metadata[key])
        return if document.is_a?(Document) && !document.write?
        return if document.data["regenerate"] || (document.is_a?(Page) && document.asset_file?)

        path = IncludeEdges.output_path(document)
        snapshot = entry.dig(IncludeEdges::OUTPUTS, path)
        if !snapshot || snapshot["requested"] != document.data["layout"]&.to_s || output_changed?(snapshot, entry)
          carve_pending[document] = true
        end
      end

      def carve_pending
        @carve_pending ||= {}.compare_by_identity
      end

      def output_changed?(snapshot, entry)
        return true unless snapshot["source"].eql?(entry["mtime"])

        # A render hook may have supplied the layout. Check those names
        # against today's reader before the hook has had a chance to run.
        initial = snapshot["renderer"]
        return true unless initial && initial.eql?(site.carve_initial_inputs(initial.keys))

        layouts = snapshot["layouts"]
        return true unless layouts && layouts.eql?(site.carve_layout_inputs(layouts.keys))

        return true if snapshot.fetch("layout_files", {}).any? { |path, seen| !site.carve_file_state(path).eql?(seen) }

        snapshot["includes"].any? { |path, seen| !site.carve_file_state(path).eql?(seen) }
      end

      def clear_cache
        @carve_forgotten = nil
        @carve_reports = nil
        super
      end

      # Include paths reported per [metadata key, page] during this build.
      def carve_reports
        @carve_reports ||= {}
      end

      def add_dependency(path, dependency)
        site.carve_dependency(path, dependency) unless disabled?
        IncludeEdges.refresh(self, dependency) unless disabled?
        super
      end

      private

      def forget_carve_edges(document)
        Array(site.converters).each do |converter|
          next unless converter.is_a?(Jekyll::Carve::Converter)

          key = converter.include_edges_key(document)
          forgotten = (@carve_forgotten ||= {})
          next if key.nil? || forgotten.key?(key)

          forgotten[key] = true
          # Settle the key's own answer first: a page with `regenerate: true`
          # renders unchecked, and a sibling generated from the same source
          # must still see the edges this reset is about to settle.
          modified?(key)
          IncludeEdges.forget(self, key) { |path| converter.matches(File.extname(path)) }
        end
      end

      def existing_file_modified?(path)
        entry = metadata[path]
        return super if entry["deps"].empty? && !entry[IncludeEdges::WATCH]

        DependencyWalk.new(self).modified?(path)
      end
    end
  end
end

Jekyll::Renderer.prepend(Jekyll::Carve::LayoutUse)
Jekyll::Site.prepend(Jekyll::Carve::RetryBuild)
Jekyll::Regenerator.prepend(Jekyll::Carve::CycleSafeRegenerator)
Jekyll::LayoutReader.prepend(Jekyll::Carve::LayoutReadSnapshot)
