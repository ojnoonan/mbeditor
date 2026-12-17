# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class EditorStateServiceTest < ActiveSupport::TestCase
    test "instantiates with a workspace_root Pathname" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_instance_of EditorStateService, service
      end
    end

    test "read_state returns empty hash when workspace state file does not exist" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_equal({}, service.read_state)
      end
    end
    test "ai selection is nil until saved, then round-trips per workspace, empty included" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_nil service.read_ai_selection
        service.write_ai_selection(%w[app Gemfile])
        assert_equal %w[app Gemfile], EditorStateService.new(Pathname.new(dir)).read_ai_selection
        service.write_ai_selection([])
        assert_equal [], service.read_ai_selection
        assert_nil service.read_ai_selection_groups
        g = [{ "id" => "picked", "label" => "Picked", "paths" => ["app"], "notes" => {} }]
        service.write_ai_selection(["app"], g)
        assert_equal g, service.read_ai_selection_groups
        assert_equal({}, service.read_state)
      end
    end

    test "ai_queue round-trips, is empty before a save, and rejects oversize patches" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_equal [], service.read_ai_queue
        entry = { "name" => "a", "patch" => "p", "status" => "ready" }
        service.write_ai_queue([entry])
        assert_equal [entry], EditorStateService.new(Pathname.new(dir)).read_ai_queue
        assert_raises(EditorStateService::PayloadTooLargeError) do
          service.write_ai_queue([entry.merge("patch" => "x" * ((5 * 1024 * 1024) + 1))])
        end
      end
    end

    test "write_state / read_state round-trips data" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        data = { "openFiles" => ["a.rb"], "activeFile" => "a.rb" }
        service.write_state(data)
        assert_equal data, service.read_state
      end
    end

    test "write_state fails fast with LockTimeoutError instead of blocking on a held lock" do
      Dir.mktmpdir do |dir|
        root = Pathname.new(dir)
        service = EditorStateService.new(root, lock_timeout: 0.2)
        path = root.join("tmp", "mbeditor_workspace.json")
        FileUtils.mkdir_p(path.dirname)
        # The write lock lives on the sidecar, not the state file itself.
        holder = File.open("#{path}.lock", File::RDWR | File::CREAT)
        holder.flock(File::LOCK_EX)

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        assert_raises(EditorStateService::LockTimeoutError) do
          service.write_state({ "a" => 1 })
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        assert_operator elapsed, :<, 2.0, "a save must not hang indefinitely behind a stuck lock holder"
      ensure
        holder&.flock(File::LOCK_UN)
        holder&.close
      end
    end

    test "read_branch_state returns empty hash when branch states file does not exist" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_equal({}, service.read_branch_state("main"))
      end
    end

    test "read_branch_state returns empty hash when branch key is absent from file" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        service.write_branch_state("other", { "x" => 1 })
        assert_equal({}, service.read_branch_state("main"))
      end
    end

    test "write_branch_state / read_branch_state round-trips data for a given branch" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        data = { "leftPane" => "a.rb", "rightPane" => nil }
        service.write_branch_state("main", data)
        assert_equal data, service.read_branch_state("main")
      end
    end

    test "write_branch_state does not overwrite other branches" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        service.write_branch_state("main", { "a" => 1 })
        service.write_branch_state("feature/x", { "b" => 2 })
        assert_equal({ "a" => 1 }, service.read_branch_state("main"))
        assert_equal({ "b" => 2 }, service.read_branch_state("feature/x"))
      end
    end

    test "write_branch_state raises InvalidBranchError on invalid branch name" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_raises(EditorStateService::InvalidBranchError) do
          service.write_branch_state("bad name!", { "x" => 1 })
        end
      end
    end

    test "write_branch_state raises PayloadTooLargeError when payload exceeds STATE_MAX_BYTES" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        oversized = { "x" => "y" * (EditorStateService::STATE_MAX_BYTES + 1) }
        assert_raises(EditorStateService::PayloadTooLargeError) do
          service.write_branch_state("main", oversized)
        end
      end
    end

    test "prune_branch_states returns empty array when no branch states file exists" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        assert_equal [], service.prune_branch_states(active_branches: ["main"])
      end
    end

    test "prune_branch_states removes branches absent from active_branches and returns their names" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        service.write_branch_state("main", { "a" => 1 })
        service.write_branch_state("old-feature", { "b" => 2 })
        service.write_branch_state("another-old", { "c" => 3 })

        pruned = service.prune_branch_states(active_branches: ["main"])
        assert_equal %w[old-feature another-old].sort, pruned.sort
        assert_equal({ "a" => 1 }, service.read_branch_state("main"))
        assert_equal({}, service.read_branch_state("old-feature"))
      end
    end

    test "prune_branch_states returns empty array when all branches are still active" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        service.write_branch_state("main", { "a" => 1 })
        pruned = service.prune_branch_states(active_branches: ["main"])
        assert_equal [], pruned
      end
    end

    test "prune_branch_states logs an error when the branch states file is corrupt" do
      Dir.mktmpdir do |dir|
        path = Pathname.new(dir).join("tmp")
        FileUtils.mkdir_p(path)
        File.write(path.join("mbeditor_branch_states.json"), "{ not valid json")

        log = StringIO.new
        original_logger = Rails.logger
        Rails.logger = Logger.new(log)
        begin
          service = EditorStateService.new(Pathname.new(dir))
          pruned = service.prune_branch_states(active_branches: ["main"])
          assert_equal [], pruned
        ensure
          Rails.logger = original_logger
        end

        assert_match(/mbeditor/, log.string)
        assert_match(/branch_states/i, log.string)
      end
    end

    test "write_state raises PayloadTooLargeError when payload exceeds STATE_MAX_BYTES" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        oversized = { "x" => "y" * (EditorStateService::STATE_MAX_BYTES + 1) }
        assert_raises(EditorStateService::PayloadTooLargeError) do
          service.write_state(oversized)
        end
      end
    end
    test "archived AI threads are filed per branch, capped, and taken once" do
      Dir.mktmpdir do |dir|
        service = EditorStateService.new(Pathname.new(dir))
        round = ->(task) { [{ "id" => "r", "task" => task, "refs" => [] }] }
        service.archive_ai_thread("main", [], [])
        assert_equal [], service.list_ai_threads("main")

        (EditorStateService::AI_THREADS_PER_BRANCH + 1).times { |i| service.archive_ai_thread("main", round.call("t#{i}"), []) }
        service.archive_ai_thread("other", round.call("x" * 100), [{ "name" => "n" }])
        listed = service.list_ai_threads("main")
        assert_equal EditorStateService::AI_THREADS_PER_BRANCH, listed.size
        assert_equal "t#{EditorStateService::AI_THREADS_PER_BRANCH}", listed.first["title"]
        assert_equal "t1", listed.last["title"]
        assert_equal 1, listed.first["rounds"]

        other = service.list_ai_threads("other").first
        assert_equal 80, other["title"].size
        taken = service.take_ai_thread(other["id"])
        assert_equal [{ "name" => "n" }], taken["queue"]
        assert_nil service.take_ai_thread(other["id"])
        assert_equal [], service.list_ai_threads("other")
      end
    end

    test "STATE_MAX_BYTES is defined on the service class" do
      assert_equal 1 * 1024 * 1024, EditorStateService::STATE_MAX_BYTES
    end

    test "SAFE_BRANCH_NAME is defined on the service class" do
      assert_match EditorStateService::SAFE_BRANCH_NAME, "main"
      refute_match EditorStateService::SAFE_BRANCH_NAME, "bad name!"
    end
  end
end
