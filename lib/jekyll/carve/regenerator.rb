# frozen_string_literal: true

require_relative "layout_report"
require_relative "layout_reads"
require_relative "output_graph"
require_relative "incremental_site"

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
      # Settings behind the Carve excerpts on a page in another format, by output.
      EXCERPTS = "carve_excerpts"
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
      # A watch on a layout file a page's last render requested is kept, as
      # Jekyll cannot register a missing layout. Where Jekyll gets no layout
      # from that file, `LayoutReads` watches for one instead.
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
          report.stage(entry, output, page)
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
        return if dropped.empty? && !entry.key?(LayoutReads::KEY)

        requested = layouts.flat_map do |output, names|
          dirs = now(dir_map[output])
          filter = filters[output]
          by_name = filter && filter["by_name"]
          names.select { |name| layout_key?(name) }.map do |name|
            [[name], dirs, by_name ? by_name[name] : filter]
          end
        end
        LayoutReads.prune(entry, requested)
        above = links(site.source).first | (site.theme ? links(site.theme.root).first : [])
        named = tied(dropped, requested, layout_links(requested, scans) - above, above)
        read = tied(named, requested, layout_links(requested, scans, read: true) - above, above, read: true)
        (dropped - read).each { |path| watch.delete(path) }
        LayoutReads.add(entry, requested) unless read.size == named.size
        entry[TIED] = read unless read.empty?
      end

      # The dropped includes that steer a requested layout: by the names in
      # the layouts directories, or with `read` only by files Jekyll reads.
      def tied(dropped, requested, through, above, read: false)
        dropped.select do |path|
          next true if linked_through?(path, through, above)

          candidates = hops(path)
          requested.any? { |names, dirs, rules| names.any? && layout_hop?(candidates, names, dirs, rules, read: read) }
        end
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
      def layout_links(requested, scans, read: false)
        requested.flat_map do |names, dirs, rules|
          Array(dirs).product(names).flat_map do |dir, name|
            scans[[dir, name, rules, read]] ||= layout_file_links(dir, name, rules, read: read)
          end
        end.uniq
      end

      # The directory links on the way count even while no layout file
      # exists: re-pointing one can bring the layout in. With `read`, only
      # the links to files Jekyll reads count.
      def layout_file_links(dir, name, rules = nil, read: false)
        on_the_way = links(File.dirname(File.join(dir, name))).first
        files = LayoutReads.entries(dir, name, rules)
        files.select! { |relative| LayoutReads.read?(rules, dir, relative) } if read
        return [] if read && files.empty?

        on_the_way + files.flat_map do |relative|
          found, reached = links(File.join(dir, relative))
          found + [reached]
        end
      rescue SystemCallError, ArgumentError, EncodingError
        read ? [] : on_the_way || []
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
      def layout_hop?(candidates, layouts, dirs, rules = nil, read: false)
        candidates.any? do |candidate|
          next false unless File.basename(candidate).b.match?(/\A[^.].*\./mn)
          next layouts.any? { |name| candidate.split(".")[0..-2].join(".").end_with?("/#{name}") } if dirs.nil?

          dirs.any? do |dir|
            relative = candidate.delete_prefix(dir)
            candidate.start_with?(dir) && layouts.include?(relative.split(".")[0..-2].join(".")) &&
              (read ? LayoutReads.read?(rules, dir, relative) : layout_entry?(rules, relative))
          end
        rescue ArgumentError, EncodingError
          false
        end
      end

      # The settings a page's layout entries were filtered with, kept per
      # output like its layout directories; nil (not read) keeps watches.
      def layout_filter(site)
        { "source" => String.new(site.source), "safe" => site.safe, "exclude" => patterns(site.exclude), "include" => patterns(site.include) }
      end

      def patterns(values)
        Array(values).map do |value|
          case value
          when String then String.new(value)
          when Regexp then Regexp.new(value)
          else LayoutSelection.key(value)
          end
        end.uniq
      end

      # Whether `LayoutReader` can read `relative` (to a layouts directory)
      # under the recorded `rules`: no hidden directory (`Dir["**/*.*"]`),
      # then `EntryFilter`'s name rules, relative to the layouts directory
      # as the reader runs it. Rules that depend on the file system are in
      # `LayoutReads.read?`. No rules recorded, or an error, counts as read.
      def layout_entry?(rules, relative)
        return true if rules.nil?
        return rules.any? { |part| layout_entry?(part, relative) } if rules.is_a?(Array)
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
      def output_path(page, dest = page.site.dest)
        relative = File.path(page.destination(dest)).delete_prefix(File.join(dest, ""))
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
        return unless regenerator.carve_recorded.add?(target)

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
        fired = LayoutReads.settle(entry)
        watch = entry[WATCH]
        return fired unless watch.is_a?(Hash)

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
            layout.instance_variable_set(:@carve_read_state, [String.new(File.path(layout.path)), IncludeEdges.state(layout.path)])
          end
          site.carve_fresh_reader(layouts, filter)
        end
      end
    end

    module CycleSafeRegenerator
      # Jekyll memoizes this setting even when a reused site changes mode.
      def disabled?
        self.disabled = !site.incremental?
      end

      def write_metadata
        site.carve_finish_writes unless disabled?
        super
      end

      # A Carve page about to render settles its edges here, once per key and
      # build, before any render hook or Liquid registers edges.
      def regenerate?(document)
        result = super
        if document.is_a?(StaticFile) && (site.carve_retry? || carve_pending.key?(document))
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
        carve_recorded << path
        retained = metadata[path]&.slice(IncludeEdges::OUTPUTS, IncludeEdges::EXCERPTS, "carve_suppliers", "carve_unwritten")
        super.tap { metadata[path].merge!(retained) if retained }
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
        if !OutputSnapshot.valid?(snapshot) || snapshot["destination"] != IncludeEdges.resolve(site.dest) ||
           snapshot["settings"] != site.carve_settings || !File.exist?(path) || snapshot["requested"] != document.data["layout"]&.to_s ||
           !snapshot["raw"].eql?(site.carve_raw_request) || site.carve_registrations(key) != snapshot["registered"] ||
           output_changed?(snapshot, entry, document) || site.carve_graph.stale?(key)
          site.carve_graph.changed(key)
          carve_pending[document] = true
        end
      end

      def check_carve_excerpts(document, key)
        shown = metadata.dig(key, IncludeEdges::EXCERPTS)
        return if shown.nil? || (document.is_a?(Document) && !document.write?)
        return if document.data["regenerate"] || (document.is_a?(Page) && document.asset_file?)

        settings = shown[IncludeEdges.output_path(document)]
        carve_pending[document] = true if settings && settings != site.carve_settings
      end

      def record_carve_excerpts(document, key, used)
        entry = metadata[key]
        return if entry.nil? || (used.empty? && !entry.key?(IncludeEdges::EXCERPTS))

        shown = (entry[IncludeEdges::EXCERPTS] ||= {})
        shown.delete(path = IncludeEdges.output_path(document))
        shown[path] = OutputSnapshot.settings(used) unless used.empty?
        entry.delete(IncludeEdges::EXCERPTS) if shown.empty?
      end

      def carve_pending
        @carve_pending ||= {}.compare_by_identity
      end

      def output_changed?(snapshot, entry, document)
        return true unless snapshot["source"].eql?(entry["mtime"])
        return true if LayoutReport.resolution_changed?(site, snapshot, document)

        # A render hook may have supplied the layout. Check those names
        # against today's reader before the hook has had a chance to run.
        initial = snapshot["renderer"]
        return true unless initial && initial.eql?(site.carve_renderer_inputs(snapshot))

        layouts = snapshot["layouts"]
        return true unless layouts && layouts.eql?(site.carve_layout_inputs(layouts.keys))

        return true if snapshot.fetch("layout_files", {}).any? { |path, seen| !site.carve_file_state(path).eql?(seen) }

        [snapshot["includes"], snapshot["indirect"]].compact.any? do |inputs|
          inputs.any? { |path, seen| !site.carve_file_state(path).eql?(seen) }
        end
      end

      def clear_cache
        @carve_forgotten = nil
        @carve_reports = nil
        @carve_recorded = nil
        super
      end

      # Include paths reported per [metadata key, page] during this build.
      def carve_reports
        @carve_reports ||= {}
      end

      def add_dependency(path, dependency)
        path = String.new(path) if path.is_a?(String) && !path.instance_of?(String)
        dependency = String.new(dependency) if dependency.is_a?(String) && !dependency.instance_of?(String)
        site.carve_dependency(path, dependency) unless disabled?
        IncludeEdges.refresh(self, dependency) unless disabled?
        super
      end

      # Record a file as an excerpt reads it, before a page shows that excerpt.
      def carve_read(path)
        return if disabled?

        metadata.key?(path) ? IncludeEdges.refresh(self, path) : add(path)
      end

      # Files recorded during this build. The first state stays: a later reader
      # may see an edit, but the pages rendered before it did not.
      def carve_recorded
        @carve_recorded ||= Set.new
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
