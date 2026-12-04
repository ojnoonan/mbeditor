# frozen_string_literal: true

require "digest"
require "json"

module Mbeditor
  # Content-addressed copies of the files an AI bundle exported, keyed by git
  # blob id. A returned diff names its base in `index <old>..<new>`; with that
  # base PatchApplyService can 3-way merge a patch that no longer applies to
  # the workspace as it now is.
  class AiBlobStore
    DIR = "tmp/mbeditor_ai_blobs"
    MAX_BYTES = 256 * 1024 * 1024
    MIN_PREFIX = 7
    MANIFEST = "branches.json"

    def self.sha(bytes)
      bytes = bytes.b
      Digest::SHA1.hexdigest("blob #{bytes.bytesize}\0".b + bytes)
    end

    def initialize(root)
      @dir = File.join(root.to_s, DIR)
    end

    # Stores +bytes+ and returns its id. A blob already there is only touched,
    # so what is still in use outlives what is not when prune! runs.
    def put(bytes)
      id = self.class.sha(bytes)
      path = File.join(@dir, id)
      if File.exist?(path)
        FileUtils.touch(path)
      else
        FileUtils.mkdir_p(@dir)
        tmp = "#{path}.#{Process.pid}.tmp"
        File.binwrite(tmp, bytes)
        File.rename(tmp, path)
      end
      id
    end

    # Bytes for a hex prefix of at least MIN_PREFIX characters, or nil when it
    # is short, unknown or ambiguous.
    def find(prefix)
      prefix = prefix.to_s.downcase
      return unless prefix.match?(/\A\h{#{MIN_PREFIX},40}\z/)

      hits = Dir.glob(File.join(@dir, "#{prefix}*")).select { |p| File.basename(p).match?(/\A\h{40}\z/) }
      File.binread(hits.first) if hits.length == 1
    rescue SystemCallError
      nil
    end

    # Notes that +ids+ were exported on +branch+ (one manifest write per export).
    def record_branch(ids, branch)
      return if branch.to_s.empty? || branch == "HEAD" || ids.empty?

      map = read_manifest
      ids.uniq.each { |id| map[id] = (Array(map[id]) | [branch]) }
      FileUtils.mkdir_p(@dir)
      write_manifest(map)
    end

    # Distinct branches recorded for blobs matching these hex prefixes.
    def branches_for(prefixes)
      prefixes = prefixes.map { |x| x.to_s.downcase }.select { |x| x.match?(/\A\h{#{MIN_PREFIX},40}\z/) }
      return [] if prefixes.empty?

      read_manifest.select { |id, _| prefixes.any? { |x| id.start_with?(x) } }.values.flatten.uniq
    end

    # Oldest-mtime-first until the total is under MAX_BYTES.
    def prune!(max = MAX_BYTES)
      files = Dir.glob(File.join(@dir, "*")).filter_map do |p|
        next if File.basename(p) == MANIFEST

        st = File.stat(p)
        [p, st.mtime, st.size] if st.file?
      rescue SystemCallError
        nil
      end
      total = files.sum { |f| f[2] }
      files.sort_by { |f| f[1] }.each do |path, _, size|
        break if total <= max

        FileUtils.rm_f(path)
        total -= size
      end
      map = read_manifest
      kept = map.select { |id, _| File.exist?(File.join(@dir, id)) }
      write_manifest(kept) unless kept.size == map.size
    end

    private

    def read_manifest
      data = JSON.parse(File.read(File.join(@dir, MANIFEST)))
      data.is_a?(Hash) ? data : {}
    rescue SystemCallError, JSON::ParserError
      {}
    end

    def write_manifest(map)
      path = File.join(@dir, MANIFEST)
      tmp = "#{path}.#{Process.pid}.tmp"
      File.write(tmp, JSON.generate(map))
      File.rename(tmp, path)
    end
  end
end
