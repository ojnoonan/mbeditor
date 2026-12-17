# frozen_string_literal: true

module Mbeditor
  class EditorStateService
    PayloadTooLargeError = Class.new(StandardError)
    InvalidBranchError   = Class.new(StandardError)
    LockTimeoutError     = Class.new(StandardError)

    STATE_MAX_BYTES   = 1 * 1024 * 1024
    SAFE_BRANCH_NAME  = /\A[a-zA-Z0-9._\-\/]+\z/
    # State writes take an exclusive file lock shared with EditorChannel. A
    # blocking acquire would let a single stuck holder (e.g. a request paused at
    # a breakpoint mid-write) wedge every later save indefinitely, so the lock
    # is acquired non-blocking with a bounded retry and gives up with a clear
    # error rather than hanging the worker.
    DEFAULT_LOCK_TIMEOUT = 5.0

    def initialize(workspace_root, lock_timeout: DEFAULT_LOCK_TIMEOUT)
      @root = workspace_root
      @lock_timeout = lock_timeout
    end

    def read_state
      locked_json_file(workspace_path).read
    rescue JSON::ParserError, Errno::ENOENT
      {}
    end

    def read_branch_state(branch)
      locked_json_file(branch_states_path).read[branch] || {}
    rescue JSON::ParserError, Errno::ENOENT
      {}
    end

    def write_branch_state(branch, state)
      raise InvalidBranchError, "Invalid branch name" unless branch.match?(SAFE_BRANCH_NAME)
      payload_json = state.to_json
      raise PayloadTooLargeError, "State payload too large" if payload_json.bytesize > STATE_MAX_BYTES
      file = locked_json_file(branch_states_path)
      file.with_lock do
        existing = file.read
        # Auto-save fires on a timer even with no changes; skip the full-file
        # rewrite when this branch's entry is already identical.
        next if existing[branch] == JSON.parse(payload_json)

        existing[branch] = state
        file.write(existing)
      end
      nil
    end

    def prune_branch_states(active_branches:)
      path = branch_states_path
      return [] unless File.exist?(path)
      file = locked_json_file(path)
      pruned = []
      file.with_lock do
        all = begin
          file.read
        rescue JSON::ParserError => e
          Rails.logger.error("[mbeditor] EditorStateService#prune_branch_states: discarding corrupt branch_states JSON at #{path}: #{e.message}")
          {}
        end
        pruned = all.keys - active_branches
        if pruned.any?
          pruned.each { |b| all.delete(b) }
          file.write(all)
        end
      end
      pruned
    end

    def write_state(state)
      payload = state.to_json
      raise PayloadTooLargeError, "State payload too large" if payload.bytesize > STATE_MAX_BYTES
      file = locked_json_file(workspace_path)
      file.with_lock { file.write(payload) }
      nil
    end

    # The AI export's ticked folders, per workspace. Its own file: the client
    # rewrites the workspace state wholesale on a timer, which would drop a key
    # it does not know about. Nil until first saved (the modal then uses its
    # defaults).
    def read_ai_selection
      dirs = locked_json_file(ai_selection_path).read["dirs"]
      dirs.is_a?(Array) ? dirs.grep(String) : nil
    rescue JSON::ParserError, Errno::ENOENT
      nil
    end

    # The export's groups ([{id, label, paths, notes}]), saved beside the flat dirs so a reload
    # keeps "Open tabs" / "Related" / "Picked" as the user built them. Nil before a save.
    def read_ai_selection_groups
      groups = locked_json_file(ai_selection_path).read["groups"]
      groups.is_a?(Array) ? groups : nil
    rescue JSON::ParserError, Errno::ENOENT
      nil
    end

    def write_ai_selection(dirs, groups = nil)
      payload = { "dirs" => dirs, "groups" => groups }.to_json
      raise PayloadTooLargeError, "State payload too large" if payload.bytesize > STATE_MAX_BYTES
      file = locked_json_file(ai_selection_path)
      file.with_lock { file.write(payload) }
      nil
    end

    # The AI dialog's apply queue (patch text is stored, never interpreted).
    AI_QUEUE_MAX_ENTRIES = 50
    AI_QUEUE_MAX_PATCH_BYTES = 5 * 1024 * 1024

    def read_ai_queue
      queue = locked_json_file(ai_queue_path).read["queue"]
      queue.is_a?(Array) ? queue : []
    rescue JSON::ParserError, Errno::ENOENT
      []
    end

    def write_ai_queue(entries)
      queue = entries.first(AI_QUEUE_MAX_ENTRIES)
      raise PayloadTooLargeError, "Queue too large" if queue.sum { |e| e["patch"].bytesize } > AI_QUEUE_MAX_PATCH_BYTES
      file = locked_json_file(ai_queue_path)
      file.with_lock { file.write({ "queue" => queue }.to_json) }
      nil
    end

    # The AI panel's thread: the rounds of task + references sent so far.
    AI_THREAD_MAX_ROUNDS = 200

    def read_ai_thread
      rounds = locked_json_file(ai_thread_path).read["rounds"]
      rounds.is_a?(Array) ? rounds : []
    rescue JSON::ParserError, Errno::ENOENT
      []
    end

    def write_ai_thread(rounds)
      payload = { "rounds" => rounds.first(AI_THREAD_MAX_ROUNDS) }.to_json
      raise PayloadTooLargeError, "Thread too large" if payload.bytesize > STATE_MAX_BYTES
      file = locked_json_file(ai_thread_path)
      file.with_lock { file.write(payload) }
      nil
    end

    # Archived threads, newest last on disk, filed by git branch.
    AI_THREADS_PER_BRANCH = 20

    def list_ai_threads(branch)
      read_ai_threads.select { |t| t["branch"] == branch }.reverse.map do |t|
        { "id" => t["id"], "title" => t["title"], "savedAt" => t["savedAt"], "rounds" => t["rounds"].size }
      end
    end

    def archive_ai_thread(branch, rounds, queue)
      return if rounds.empty? && queue.empty?
      file = locked_json_file(ai_threads_path)
      file.with_lock do
        threads = read_ai_threads
        title = rounds.first && rounds.first["task"].to_s[0, 80]
        threads << { "id" => SecureRandom.hex(8), "branch" => branch, "title" => title.presence || "Untitled",
                     "savedAt" => Time.now.utc.iso8601, "rounds" => rounds, "queue" => queue }
        keep = threads.select { |t| t["branch"] == branch }.last(AI_THREADS_PER_BRANCH)
        threads = threads.reject { |t| t["branch"] == branch } + keep
        payload = { "threads" => threads }.to_json
        raise PayloadTooLargeError, "Thread archive too large" if payload.bytesize > STATE_MAX_BYTES
        file.write(payload)
      end
      nil
    end

    def take_ai_thread(id)
      file = locked_json_file(ai_threads_path)
      file.with_lock do
        threads = read_ai_threads
        found = threads.find { |t| t["id"] == id }
        file.write({ "threads" => threads - [found] }.to_json) if found
        found
      end
    end

    private

    def read_ai_threads
      threads = locked_json_file(ai_threads_path).read["threads"]
      threads.is_a?(Array) ? threads : []
    rescue JSON::ParserError, Errno::ENOENT
      []
    end

    def ai_threads_path
      @root.join("tmp", "mbeditor_ai_threads.json")
    end

    def ai_thread_path
      @root.join("tmp", "mbeditor_ai_thread.json")
    end

    def ai_queue_path
      @root.join("tmp", "mbeditor_ai_queue.json")
    end

    def ai_selection_path
      @root.join("tmp", "mbeditor_ai_selection.json")
    end

    def locked_json_file(path)
      LockedJsonFile.new(path, lock_timeout: @lock_timeout, error_class: LockTimeoutError)
    end

    def workspace_path
      @root.join("tmp", "mbeditor_workspace.json")
    end

    def branch_states_path
      @root.join("tmp", "mbeditor_branch_states.json")
    end
  end
end
