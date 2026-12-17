# frozen_string_literal: true

module Mbeditor
  # Checks and applies a unified diff pasted from a chat reply, with
  # `git apply` (it works outside a repository too).
  #
  # The patch goes in on stdin rather than a Tempfile: nothing to clean up, and
  # ProcessRunner already drains and bounds the pipes.
  class PatchApplyService
    MAX_PATCH_BYTES = 5 * 1024 * 1024
    TIMEOUT = 30
    OUTPUT_CAP = 1024 * 1024
    GIT_APPLY = %w[git -c core.quotepath=off apply --whitespace=nowarn].freeze
    NO_BASE = "The editor does not know the base this patch was made from, so it cannot merge it. Export a fresh bundle."

    # Message is shown to the user verbatim; for a failed apply it is git's
    # stderr, which names the failing hunk.
    class Error < StandardError; end

    def initialize(workspace_root)
      @root = workspace_root.to_s
    end

    # Returns { ok:, files: [{path, added, removed, status, outcome, error?}],
    # output:, patch: } where patch is the normalised text that was checked or
    # applied. outcome is "clean", "already_applied", "merged" or "conflict".
    #
    # A patch that applies as a whole is all "clean". Otherwise each file is
    # judged alone, and a modified file whose `index` line names a base kept by
    # AiBlobStore is 3-way merged into what is on disk now. A real apply with a
    # conflict writes nothing unless +skip_conflicts+; conflicts are then left
    # alone and the rest is written.
    #
    # +blocked+ is an optional predicate over a workspace-relative path; a patch
    # touching a path it accepts is refused before anything is written.
    def call(raw_patch, check: true, blocked: nil, skip_conflicts: false)
      patch = normalize(raw_patch)
      reject_symlinks!(patch)
      prefix = git_prefix

      # A workspace below the repository root: git reads `diff --git` paths as
      # repo-root-relative, the AI wrote them workspace-relative.
      base = GIT_APPLY.dup
      base << "--directory=#{prefix}" unless prefix.empty?

      args, check_error = pick_args(base, patch)
      files = list_files(patch, args, prefix)
      reject_blocked!(files, blocked)

      if check_error.nil?
        files.each { |f| f[:outcome] = "clean" }
        result = check ? nil : run!(args, patch)
        remember(files, diff_sections(patch)) unless check
        return { ok: true, files: files, output: result ? result[:stderr].strip : "", patch: patch, export_branches: export_branches(patch) }
      end

      sections = diff_sections(patch)
      raise check_error unless sections.length == files.length && sections.all? { |sec| sec.start_with?("diff --git ") }

      merged = {}
      files.zip(sections) { |f, sec| judge(f, sec, base, merged) }
      conflicts = files.select { |f| f[:outcome] == "conflict" }
      unless check
        if conflicts.any? && !skip_conflicts
          raise Error, "#{conflicts.length} file(s) did not apply, nothing was written:\n#{conflicts.map { |f| f[:error] }.join("\n")}"
        end
        write(files, sections, merged, base, blocked)
        remember(files, sections)
      end
      { ok: conflicts.empty?, files: files, output: "", patch: patch, export_branches: export_branches(patch) }
    end

    # Stores each modified file's post-image so the next patch of a series, whose
    # `index` base is this one's result, can be 3-way merged even when this one
    # was skipped. Bases come from the store or the workspace; a no-op once
    # known. Never raises: a patch that does not parse is judged at apply time.
    def learn(raw_patch)
      store = AiBlobStore.new(@root)
      diff_sections(normalize(raw_patch)).each do |sec|
        old, new = sec.match(/^index (\h{7,40})\.\.(\h{7,40})/)&.captures
        rel = sec[%r{\Adiff --git a/(.+) b/\1$}, 1]
        next if rel.nil? || old.match?(/\A0+\z/) || store.find(new)

        path = File.join(@root, rel)
        base_bytes = store.find(old) || (File.binread(path) if File.file?(path) && !File.symlink?(path) && AiBlobStore.sha(File.binread(path)).start_with?(old))
        target = base_bytes && post_image(sec, rel, base_bytes)
        store.put(target) if target && AiBlobStore.sha(target).start_with?(new)
      end
    rescue StandardError
      nil
    end

    private

    def diff_sections(patch)
      patch.split(/^(?=diff --git )/)
    end

    # Branches the patch's bases were exported on, but only when none of them
    # was exported on the branch checked out now. A hint, never a gate.
    def export_branches(patch)
      bases = patch.scan(/^index (\h{7,40})\.\.\h{7,40}/).flatten.reject { |i| i.match?(/\A0+\z/) }
      seen = AiBlobStore.new(@root).branches_for(bases)
      current = GitService.current_branch(@root)
      seen.include?(current) ? [] : seen
    rescue StandardError
      []
    end

    # Chat replies arrive as fenced blocks with prose around them. A bare ```
    # can never be a hunk line (those start with space, + or -).
    def normalize(raw)
      raise Error, "Patch is too large (limit #{MAX_PATCH_BYTES / 1024 / 1024} MB)." if raw.to_s.bytesize > MAX_PATCH_BYTES

      text = raw.to_s
      # A paste that is CRLF throughout gets normalised. A mixed one is a
      # patch for a CRLF file (LF structure, CRLF content) and must stay as is.
      text = text.gsub("\r\n", "\n") unless text.match?(/(?<!\r)\n/)
      lines = text.lines

      # Every diff block in the reply, fenced or not: from a diff line to the
      # closing fence (or the end of the text), then on to the next block.
      chunks = []
      while (start = lines.index { |l| l.start_with?("diff --git ", "--- ") })
        body = lines.drop(start)
        fence = body.index { |l| l.start_with?("```") }
        chunk = (fence ? body.first(fence) : body).join
        chunks << (chunk.end_with?("\n") ? chunk : "#{chunk}\n")
        lines = fence ? body.drop(fence + 1) : []
      end
      raise Error, "No diff found. Paste a unified diff (diff --git / --- / +++ lines)." if chunks.empty?

      chunks.join
    end

    # `--recount` rescues wrong hunk counts, but on a patch with no `diff --git`
    # headers it reads a `--- a/b` line as a removed line, so a failed check
    # retries without it. Returns [args, nil], or [args, error] when nothing
    # applies; the error says so if only whitespace differs.
    def pick_args(base, patch)
      variants = [base + ["--recount"], base]
      ok = variants.find { |args| passes?(args + ["--check"], patch) }
      return [ok, nil] if ok

      error = begin
        run!(variants.first + ["--check"], patch)
      rescue Error => e
        e
      end
      if variants.any? { |args| passes?(args + %w[--ignore-whitespace --check], patch) }
        error = Error.new("#{error.message}\n\nHint: line endings or trailing newline differ from the file on disk.")
      end
      [variants.first, error]
    end

    def passes?(cmd, patch, chdir = @root)
      run!(cmd, patch, chdir: chdir)
      true
    rescue Error
      false
    end

    # A symlink made by a patch can point anywhere, and later writes would go
    # through it.
    def reject_symlinks!(patch)
      return unless patch.match?(/^(?:new (?:file )?mode|index [0-9a-f]+\.\.[0-9a-f]+) 120000\b/)

      raise Error, "Refusing a patch that creates or changes a symbolic link."
    end

    def reject_blocked!(files, blocked)
      return unless blocked

      files.flat_map { |f| [f[:path], f[:from]] }.compact.each do |p|
        raise Error, "Refusing to touch #{p.inspect}: this path is excluded from editing." if blocked.call(p)
      end
    end

    # A non-repo directory gives "" (git apply works there), as does the repo root.
    def git_prefix
      r = run(%w[git rev-parse --show-prefix])
      r[:exit_status].success? ? r[:stdout].strip : ""
    end

    def list_files(patch, args, prefix)
      r = run!(args + %w[--numstat --summary -z], patch)
      tokens = r[:stdout].split("\0", -1)
      summary = tokens.pop.to_s
      created = summary.scan(/^ create mode \d+ (.+)$/).flatten.map { |p| strip(p, prefix) }
      deleted = summary.scan(/^ delete mode \d+ (.+)$/).flatten.map { |p| strip(p, prefix) }
      # A pure rename's numstat entry carries only the new name.
      renames = patch.scan(/^rename from (.+)\nrename to (.+)$/).to_h { |from, to| [to, from] }

      files = []
      until tokens.empty?
        m = tokens.shift.match(/\A(\d+|-)\t(\d+|-)\t(.*)\z/m) or next
        from = nil
        path = m[3]
        # -z numstat: a rename is an empty path followed by old then new.
        from, path = tokens.shift(2).map { |p| strip(p, prefix) } if path.empty?
        path = strip(path, prefix)
        from ||= renames[path]
        status = if from then :renamed
                 elsif created.include?(path) then :created
                 elsif deleted.include?(path) then :deleted
                 else :modified
                 end
        files << { path: path, added: m[1].to_i, removed: m[2].to_i, status: status }.tap { |f| f[:from] = from if from }
      end
      reject_unsafe!(files.flat_map { |f| [f[:path], f[:from]] }.compact)
      files
    end

    # git apply refuses most of these itself (no --unsafe-paths is ever
    # passed); this is the explicit second check, and the only one for .git.
    def reject_unsafe!(paths)
      paths.each do |p|
        segments = p.split("/")
        next unless p.start_with?("/") || p.include?("\0") || segments.include?("..") ||
                    segments.any? { |s| s.casecmp?(".git") }

        raise Error, "Refusing to touch #{p.inspect}: paths must be inside the project and not under .git."
      end
    end

    def strip(path, prefix)
      prefix.empty? ? path : path.delete_prefix(prefix)
    end

    # Sets file[:outcome] (and :error); a merge result is kept in +merged+.
    def judge(file, section, base, merged)
      _, err = pick_args(base, section)
      return file[:outcome] = "clean" unless err
      return file[:outcome] = "already_applied" if section_args(base, section, "-R", "--check")

      outcome, note = merge_with_base(file, section, merged) if file[:status] == :modified
      file[:outcome] = outcome || "conflict"
      file[:error] = outcome ? note : [err.message, note].compact.join("\n\n")
      file.delete(:error) unless file[:error]
    end

    # The first of git's two arg variants (see pick_args) that passes, or nil.
    def section_args(base, section, *extra, chdir: @root)
      [base + ["--recount"], base].find { |a| passes?(a + extra, section, chdir) }
    end

    # Returns [outcome, error]; outcome is nil when there is no usable base.
    def merge_with_base(file, section, merged)
      old = section[/^index (\h{7,40})\.\.\h{7,40}/, 1]
      store = AiBlobStore.new(@root)
      base_bytes = old && !old.match?(/\A0+\z/) && store.find(old)
      return [nil, NO_BASE] unless base_bytes

      target = post_image(section, file[:path], base_bytes) or return [nil, NO_BASE]
      store.put(target)

      current = File.binread(File.join(@root, file[:path]))
      return ["already_applied", nil] if current == target

      three_way(file, current, base_bytes, target, merged)
    rescue SystemCallError => e
      [nil, e.message]
    end

    # The file as the patch leaves it, applied to +base_bytes+ in a scratch
    # directory; nil when the patch does not apply to that base.
    def post_image(section, rel, base_bytes)
      Dir.mktmpdir("mbeditor_merge_") do |dir|
        dest = File.join(dir, rel)
        FileUtils.mkdir_p(File.dirname(dest))
        File.binwrite(dest, base_bytes)
        args = section_args(GIT_APPLY, section, "--check", chdir: dir) or return nil
        run!(args, section, chdir: dir)
        File.binread(dest)
      end
    end

    def three_way(file, current, base_bytes, target, merged)
      Dir.mktmpdir("mbeditor_merge_") do |dir|
        ours = File.join(dir, "ours")
        File.binwrite(ours, current)
        File.binwrite(File.join(dir, "base"), base_bytes)
        File.binwrite(File.join(dir, "theirs"), target)
        r = run(%w[git merge-file ours base theirs], nil, chdir: dir)
        status = r[:exit_status].exitstatus
        if status == 0
          result = File.binread(ours)
          # The patch's change is already in the file alongside local edits.
          return ["already_applied", nil] if result == current

          merged[file[:path]] = result
          return ["merged", nil]
        end
        return ["conflict", "git merge-file failed: #{r[:stderr].strip}"] unless status.between?(1, 127)

        ["conflict", "#{file[:path]}: your edits and the patch change the same lines (near line #{conflict_line(File.binread(ours), current)})."]
      end
    end

    # Line in +current+ where the first conflicting region starts.
    def conflict_line(marked, current)
      lines = marked.b.lines
      start = lines.index { |l| l.start_with?("<<<<<<< ") } or return 1
      stop = lines.index { |l| l.start_with?("=======") && lines.index(l) >= start } || start
      ours = lines[(start + 1)...stop]
      cur = current.b.lines
      at = ours.empty? ? nil : (0..(cur.length - ours.length)).find { |i| cur[i, ours.length] == ours }
      at ? at + 1 : start + 1
    end

    # A file written exactly as the patch says is the base of the next diff in
    # the chat, so keep it (a merge keeps its own target). Best effort.
    def remember(files, sections)
      return unless sections.length == files.length

      store = AiBlobStore.new(@root)
      files.zip(sections) do |f, sec|
        id = sec[/^index \h+\.\.(\h{7,40})/, 1]
        next unless id && f[:outcome] == "clean" && f[:status] != :deleted

        bytes = File.binread(File.join(@root, f[:path]))
        store.put(bytes) if AiBlobStore.sha(bytes).start_with?(id)
      end
    rescue SystemCallError
      nil
    end

    # Clean sections in one git apply, then the merged files. Conflicts and
    # already-applied files are never touched.
    def write(files, sections, merged, base, blocked)
      clean = files.zip(sections).select { |f, _| f[:outcome] == "clean" }.map(&:last).join
      unless clean.empty?
        args, err = pick_args(base, clean)
        raise err if err

        run!(args, clean)
      end
      merged.each do |rel, bytes|
        reject_unsafe!([rel])
        full = File.join(@root, rel)
        raise Error, "Refusing to touch #{rel.inspect}: this path is excluded from editing." if blocked&.call(rel)
        raise Error, "Refusing to write through a symbolic link: #{rel.inspect}." if File.symlink?(full)

        FileOperationService.new(@root).save(full, bytes)
      end
    rescue FileOperationService::FileTooLargeError
      raise Error, "A merged file is too large to save."
    end

    def run(cmd, stdin = nil, chdir: @root)
      ProcessRunner.call(cmd, timeout: TIMEOUT, stdin_data: stdin, chdir: chdir, max_bytes: OUTPUT_CAP)
    rescue ProcessRunner::TimeoutError
      raise Error, "git timed out after #{TIMEOUT}s."
    rescue Errno::EPIPE
      raise Error, "git stopped reading the patch before the end; it may be malformed."
    rescue Errno::ENOENT
      raise Error, "git is not installed; it is needed to apply patches."
    end

    def run!(cmd, stdin, chdir: @root)
      r = run(cmd, stdin, chdir: chdir)
      raise Error, (r[:stderr].presence || r[:stdout]).strip unless r[:exit_status].success?

      r
    end
  end
end
