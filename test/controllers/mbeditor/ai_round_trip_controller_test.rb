# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class AiRoundTripControllerTest < ActionDispatch::IntegrationTest
    include ActionCable::TestHelper

    PATCH = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n one\n-two\n+TWO\n"

    def setup
      @workspace = Dir.mktmpdir("mbeditor_test_")
      File.write(File.join(@workspace, "a.txt"), "one\ntwo\n")
      FileUtils.mkdir_p(File.join(@workspace, "lib"))
      File.write(File.join(@workspace, "lib", "b.rb"), "B = 1\n")
      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root       = @workspace
        c.excluded_paths       = %w[.git tmp log]
        c.authenticate_with    = nil
      end
    end

    def teardown
      FileUtils.rm_rf(@workspace)
      Mbeditor.configure { |c| c.excluded_paths = Configuration.new.excluded_paths }
    end

    def post_patch(check:, patch: PATCH, headers: { "X-Mbeditor-Client" => "1" }, **extra)
      post "/mbeditor/apply_patch", params: { patch: patch, check: check, **extra }, as: :json, headers: headers
    end

    test "ai_bundle downloads markdown with size headers" do
      post "/mbeditor/ai_bundle", params: { paths: ["lib", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      assert_equal "text/markdown", response.media_type
      assert_match(/attachment; filename="#{File.basename(@workspace)}-\d{8}-\d{4}\.md"/, response.headers["Content-Disposition"])
      assert_equal "2", response.headers["X-Mbeditor-Bundle-Files"]
      assert_equal response.body.bytesize.to_s, response.headers["X-Mbeditor-Bundle-Bytes"]
      assert_includes response.body, "=== FILE: lib/b.rb (1 lines) ==="
    end

    test "ai_bundle takes 300 paths in a POST body without a URL limit" do
      paths = Array.new(300) { |i| "lib/dir_with_a_long_name_#{i}/file_#{i}.rb" }
      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["a.txt"] + paths }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :not_found
      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: Array.new(300) { "a.txt" } }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
    end

    test "ai_bundle POST without the client header is forbidden" do
      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"] }, as: :json
      assert_response :forbidden
    end

    test "ai_bundle name is a template and the resolved file name is in a header" do
      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"], name: "my app {date}" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      name = response.headers["X-Mbeditor-Bundle-Filename"]
      assert_match(/\Amy-app-\d{8}\.md\z/, name)
      assert_match(/filename="#{Regexp.escape(name)}"/, response.headers["Content-Disposition"])
    end

    test "ai_bundle ignores the retired branch and timestamp params" do
      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"], name: "p", branch: "release/1.2", timestamp: "0" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_equal "p.md", response.headers["X-Mbeditor-Bundle-Filename"]
    end

    test "ai_bundle prompt names the file the same name would download, with the header on every response" do
      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["a.txt"], name: "proj" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_equal "proj.md", response.headers["X-Mbeditor-Bundle-Filename"]
      assert_includes response.body, "`proj.md` is a large source bundle"
      assert_includes response.body, 'BUNDLE = "/mnt/data/proj.md"'

      post "/mbeditor/ai_bundle", params: { prompt: 1, name: "proj" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_equal "proj.md", response.headers["X-Mbeditor-Bundle-Filename"]
    end

    test "ai_bundle header names the .zip when the bundle splits" do
      with_max_bytes(8) { post "/mbeditor/ai_bundle", params: { paths: ["lib", "a.txt"], split: 1, name: "proj" }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }
      assert_equal "proj.zip", response.headers["X-Mbeditor-Bundle-Filename"]

      with_max_bytes(8) { post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["lib", "a.txt"], split: 1, name: "proj" }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }
      assert_equal "proj.zip", response.headers["X-Mbeditor-Bundle-Filename"]
    end

    test "a downloaded bundle stores its files for later merges, the prompt does not" do
      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      refute File.exist?(File.join(@workspace, AiBlobStore::DIR))

      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_equal [AiBlobStore.sha("one\ntwo\n")], Dir.children(File.join(@workspace, AiBlobStore::DIR))
    end

    test "ai_bundle never sends the default junk directories" do
      FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
      File.write(File.join(@workspace, "node_modules", "x.js"), "JUNK\n")
      post "/mbeditor/ai_bundle", params: { paths: ["node_modules", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      refute_includes response.body, "=== FILE: node_modules/"
    end

    test "ai_selection is nil before a save, then returns what was saved, with the hidden paths" do
      FileUtils.mkdir_p(File.join(@workspace, "node_modules"))
      get "/mbeditor/ai_selection"

      assert_response :success
      json = JSON.parse(response.body)
      assert_nil json["dirs"]
      assert_includes json["hidden"], "node_modules"
      assert_includes json["hidden"], "public/assets"

      post "/mbeditor/ai_selection", params: { dirs: ["lib", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
      get "/mbeditor/ai_selection"
      assert_equal %w[lib a.txt], JSON.parse(response.body)["dirs"]
      assert File.exist?(File.join(@workspace, "tmp", "mbeditor_ai_selection.json"))

      post "/mbeditor/ai_selection", params: { dirs: [] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      get "/mbeditor/ai_selection"
      assert_equal [], JSON.parse(response.body)["dirs"]
    end

    test "ai_selection keeps groups and drops paths outside the workspace" do
      groups = [{ id: "picked", label: "Picked", paths: ["lib", "../etc", "/etc/passwd", 5], notes: { "lib" => "x", "n" => 1 } }, "junk"]
      post "/mbeditor/ai_selection", params: { dirs: ["lib", "../x"], groups: groups }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
      get "/mbeditor/ai_selection"
      json = JSON.parse(response.body)
      assert_equal ["lib"], json["dirs"]
      assert_equal [{ "id" => "picked", "label" => "Picked", "paths" => ["lib"], "notes" => { "lib" => "x" } }], json["groups"]
    end

    test "ai_prompt returns the default, saves to tmp, and serves the saved text in the prompt" do
      get "/mbeditor/ai_prompt"

      assert_equal AiBundleService::DEFAULT_INSTRUCTIONS, JSON.parse(response.body)["text"]

      post "/mbeditor/ai_prompt", params: { text: "- Mine.\n" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
      get "/mbeditor/ai_prompt"
      assert_equal "- Mine.", JSON.parse(response.body)["text"]
      assert_equal "- Mine.\n", File.read(File.join(@workspace, "tmp", "mbeditor-ai-prompt.md"))
      refute File.exist?(File.join(@workspace, "docs"))

      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_includes response.body, "- Mine."
    end

    test "ai_prompt rejects an oversized or non-string text and needs the client header" do
      post "/mbeditor/ai_prompt", params: { text: "x" * (AiBundleService::MAX_PROMPT_BYTES + 1) }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :content_too_large

      post "/mbeditor/ai_prompt", params: { text: ["a"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :unprocessable_content

      post "/mbeditor/ai_prompt", params: { text: "hi" }, as: :json
      assert_response :forbidden
      refute File.exist?(File.join(@workspace, "tmp", "mbeditor-ai-prompt.md"))
    end

    test "ai_queue is empty before a save, then round-trips only the allowed fields" do
      get "/mbeditor/ai_queue"
      assert_equal [], JSON.parse(response.body)["queue"]

      entry = { name: "a.diff", patch: "--- a\n+++ b\n", status: "applied", appliedAt: "10:00", extra: "x", parsed: [1] }
      post "/mbeditor/ai_queue", params: { queue: [entry] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
      get "/mbeditor/ai_queue"
      assert_equal [{ "name" => "a.diff", "patch" => "--- a\n+++ b\n", "status" => "applied", "appliedAt" => "10:00" }], JSON.parse(response.body)["queue"]
      assert File.exist?(File.join(@workspace, "tmp", "mbeditor_ai_queue.json"))

      post "/mbeditor/ai_queue", params: { queue: [] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      get "/mbeditor/ai_queue"
      assert_equal [], JSON.parse(response.body)["queue"]
    end

    test "ai_queue caps entries, rejects oversize and non-array" do
      many = Array.new(60) { |i| { name: "n#{i}", patch: "p", status: "ready" } }
      post "/mbeditor/ai_queue", params: { queue: many }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      get "/mbeditor/ai_queue"
      assert_equal 50, JSON.parse(response.body)["queue"].size

      big = [{ name: "n", patch: "x" * ((5 * 1024 * 1024) + 1), status: "ready" }]
      post "/mbeditor/ai_queue", params: { queue: big }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :content_too_large

      post "/mbeditor/ai_queue", params: { queue: "nope" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :unprocessable_content
      post "/mbeditor/ai_queue", params: { queue: ["s"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :unprocessable_content
    end

    test "ai_queue keeps the round an entry arrived under, as a string only" do
      entries = [{ name: "a", patch: "p", status: "ready", round: "r1" }, { name: "b", patch: "p", status: "ready", round: 7 }]
      post "/mbeditor/ai_queue", params: { queue: entries }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      get "/mbeditor/ai_queue"
      queue = JSON.parse(response.body)["queue"]
      assert_equal "r1", queue[0]["round"]
      refute queue[1].key?("round")
    end

    test "ai_thread is empty before a save, then round-trips only whitelisted fields and refs" do
      get "/mbeditor/ai_thread"
      assert_equal [], JSON.parse(response.body)["rounds"]

      refs = [
        { type: "lines", path: "app/a.rb", start: 18, end: 20, extra: 1 },
        { type: "file", path: "docs/x.md" },
        { type: "lines", path: "app/a.rb", start: "1", end: 2 },
        { type: "element", path: "x" },
        { type: "file", path: 3 }
      ]
      round = { id: "r1", task: "Rename it", refs: refs, createdAt: "2026-12-16T10:00:00Z", bundleName: "p.md", junk: "x" }
      post "/mbeditor/ai_thread", params: { rounds: [round] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success
      get "/mbeditor/ai_thread"
      expected = {
        "id" => "r1", "task" => "Rename it", "createdAt" => "2026-12-16T10:00:00Z", "bundleName" => "p.md",
        "refs" => [{ "type" => "lines", "path" => "app/a.rb", "start" => 18, "end" => 20 }, { "type" => "file", "path" => "docs/x.md" }]
      }
      assert_equal [expected], JSON.parse(response.body)["rounds"]
      assert File.exist?(File.join(@workspace, "tmp", "mbeditor_ai_thread.json"))

      post "/mbeditor/ai_thread", params: { rounds: [] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      get "/mbeditor/ai_thread"
      assert_equal [], JSON.parse(response.body)["rounds"]
    end

    test "ai_threads archives the thread, lists it, and restores it while archiving the current one" do
      hdr = { "X-Mbeditor-Client" => "1" }
      entry = { name: "fix", patch: PATCH, status: "pending", junk: 1 }
      post "/mbeditor/ai_threads", params: { rounds: [], queue: [] }, as: :json, headers: hdr
      get "/mbeditor/ai_threads"
      assert_equal [], JSON.parse(response.body)["threads"]

      post "/mbeditor/ai_threads", params: { rounds: [{ id: "r1", task: "First", refs: [] }], queue: [entry] }, as: :json, headers: hdr
      assert_response :success
      get "/mbeditor/ai_threads"
      first = JSON.parse(response.body)["threads"].first
      assert_equal %w[id rounds savedAt title], first.keys.sort
      assert_equal "First", first["title"]

      post "/mbeditor/ai_threads/#{first['id']}/restore", params: { rounds: [{ id: "r2", task: "Second", refs: [] }], queue: [] }, as: :json, headers: hdr
      assert_response :success
      body = JSON.parse(response.body)
      assert_equal "First", body["rounds"].first["task"]
      assert_equal [{ "name" => "fix", "patch" => PATCH, "status" => "pending" }], body["queue"]
      get "/mbeditor/ai_threads"
      assert_equal ["Second"], JSON.parse(response.body)["threads"].map { |t| t["title"] }

      post "/mbeditor/ai_threads/#{first['id']}/restore", params: { rounds: [], queue: [] }, as: :json, headers: hdr
      assert_response :not_found
      post "/mbeditor/ai_threads/nope/restore", params: { rounds: [], queue: [] }, as: :json, headers: hdr
      assert_response :not_found
      post "/mbeditor/ai_threads", params: { rounds: "x", queue: [] }, as: :json, headers: hdr
      assert_response :unprocessable_content
    end

    test "ai_thread keeps element refs with whitelisted, capped fields" do
      ref = { type: "element", selector: "div.row > button.cancel", text: "x" * 200, template: "app/views/o/_row.html.erb",
              onclick: "evil", components: [{ name: "CancelButton", path: "app/c.js", line: 3, bundle: "ux", extra: 1 },
                                            { name: 5 }, { name: "Row", line: "9" }] }
      post "/mbeditor/ai_thread", params: { rounds: [{ id: "r1", task: "t", refs: [ref, { type: "element", text: "no selector" }] }] },
                                  as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :success

      get "/mbeditor/ai_thread"
      expected = {
        "type" => "element", "selector" => "div.row > button.cancel", "text" => "x" * 80, "template" => "app/views/o/_row.html.erb",
        "components" => [{ "name" => "CancelButton", "path" => "app/c.js", "bundle" => "ux", "line" => 3 }, { "name" => "Row" }]
      }
      assert_equal [expected], JSON.parse(response.body)["rounds"][0]["refs"]
    end

    test "component_sources maps names to their declaring file and react-manifest bundle" do
      FileUtils.mkdir_p(File.join(@workspace, "app", "js"))
      File.write(File.join(@workspace, "app", "js", "cancel.js"), "// c\nvar CancelButton = function () {};\n")

      get "/mbeditor/component_sources", params: { names: %w[CancelButton Nope] }
      assert_response :success
      assert_equal({ "CancelButton" => { "path" => "app/js/cancel.js", "line" => 2 } }, JSON.parse(response.body))

      maps = { symbol_to_bundle: { "CancelButton" => "ux_orders", "Nope" => "ux_x" } }
      stub_react_manifest(-> { maps }) do
        get "/mbeditor/component_sources", params: { names: %w[CancelButton Nope] }
      end
      assert_equal({ "CancelButton" => { "path" => "app/js/cancel.js", "line" => 2, "bundle" => "ux_orders" }, "Nope" => { "bundle" => "ux_x" } },
                   JSON.parse(response.body))

      stub_react_manifest(-> { raise "stale index" }) do
        get "/mbeditor/component_sources", params: { names: %w[CancelButton] }
      end
      assert_response :success
      assert_equal({ "CancelButton" => { "path" => "app/js/cancel.js", "line" => 2 } }, JSON.parse(response.body))
    end

    def stub_react_manifest(maps)
      index = Module.new
      index.define_singleton_method(:maps) { |_config| maps.call }
      mod = Module.new
      mod.const_set(:ComponentIndex, index)
      mod.define_singleton_method(:configuration) { nil }
      Object.const_set(:ReactManifest, mod)
      yield
    ensure
      Object.send(:remove_const, :ReactManifest)
    end

    test "ai_thread rejects non-arrays, oversize payloads and a missing client header" do
      post "/mbeditor/ai_thread", params: { rounds: "nope" }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :unprocessable_content
      post "/mbeditor/ai_thread", params: { rounds: ["s"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :unprocessable_content

      big = [{ id: "r", task: "x" * ((1024 * 1024) + 1), refs: [] }]
      post "/mbeditor/ai_thread", params: { rounds: big }, as: :json, headers: { "X-Mbeditor-Client" => "1" }
      assert_response :content_too_large

      post "/mbeditor/ai_thread", params: { rounds: [] }, as: :json
      assert_response :forbidden
    end

    test "saving the ai_queue needs the client header" do
      post "/mbeditor/ai_queue", params: { queue: [] }, as: :json

      assert_response :forbidden
    end

    test "saving the ai_selection needs the client header" do
      post "/mbeditor/ai_selection", params: { dirs: ["lib"] }, as: :json

      assert_response :forbidden
    end

    test "ai_bundle without split stays one md even when large" do
      with_max_bytes(8) { post "/mbeditor/ai_bundle", params: { paths: ["lib", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }

      assert_response :success
      assert_equal "text/markdown", response.media_type
      assert_equal "1", response.headers["X-Mbeditor-Bundle-Parts"]
    end

    test "ai_bundle with split=1 too big for one file downloads one zip of numbered parts" do
      with_max_bytes(8) { post "/mbeditor/ai_bundle", params: { paths: ["lib", "a.txt"], split: 1 }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }
      name = File.basename(@workspace)

      assert_response :success
      assert_equal "application/zip", response.media_type
      assert_match(/filename="#{name}-\d{8}-\d{4}\.zip"/, response.headers["Content-Disposition"])
      assert_equal "2", response.headers["X-Mbeditor-Bundle-Parts"]
      assert_equal "2", response.headers["X-Mbeditor-Bundle-Files"]
      assert_equal "PK", response.body.b[0, 2]
      stamp = response.headers["Content-Disposition"][/-(\d{8}-\d{4})\.zip/, 1]
      assert_includes response.body.b, "#{name}-#{stamp}-1-of-2.md".b
      assert_includes response.body.b, "#{name}-#{stamp}-2-of-2.md".b
    end

    test "ai_bundle that fits is one md with Parts 1" do
      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_equal "1", response.headers["X-Mbeditor-Bundle-Parts"]
      assert_equal "text/markdown", response.media_type
    end

    test "ai_bundle ignores the retired parts and part params" do
      post "/mbeditor/ai_bundle", params: { paths: ["a.txt"], parts: 3, part: 2 }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      assert_match(/-\d{8}-\d{4}\.md"/, response.headers["Content-Disposition"])
    end

    test "ai_bundle prompt=1 with paths names the .md when the selection fits" do
      post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["lib", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      assert_equal "1", response.headers["X-Mbeditor-Bundle-Parts"]
      assert_equal "14", response.headers["X-Mbeditor-Bundle-Bytes"]
      assert_match(/#{Regexp.escape(File.basename(@workspace))}-\d{8}-\d{4}\.md` is a large source bundle/, response.body)
    end

    test "ai_bundle prompt=1 with paths names the one .zip when the selection splits" do
      with_max_bytes(8) { post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["lib", "a.txt"], split: 1 }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }

      assert_response :success
      assert_equal "2", response.headers["X-Mbeditor-Bundle-Parts"]
      assert_match(/#{Regexp.escape(File.basename(@workspace))}-\d{8}-\d{4}\.zip` is a zip of 2 markdown parts/, response.body)
      refute_includes response.body, "Upload all"
    end

    test "ai_bundle prompt=1 with a selection too big for three parts is 413" do
      with_max_bytes(2) { post "/mbeditor/ai_bundle", params: { prompt: 1, paths: ["lib", "a.txt"], split: 1 }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }

      assert_response :content_too_large
      assert_match(/even split into 3 parts/, JSON.parse(response.body)["error"])
    end

    test "ai_bundle prompt=1 returns the plain-text prompt without needing paths" do
      post "/mbeditor/ai_bundle", params: { prompt: 1 }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      assert_equal "text/plain", response.media_type
      assert_match(/`#{Regexp.escape(File.basename(@workspace))}-\d{8}-\d{4}\.md` is a large source bundle/, response.body)
      assert response.body.end_with?("TASK: ")
      refute_includes response.body, "B = 1"
    end

    test "ai_bundle rejects paths outside the workspace" do
      post "/mbeditor/ai_bundle", params: { paths: ["../etc"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :forbidden
    end

    test "ai_bundle needs paths" do
      post "/mbeditor/ai_bundle", params: {}, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :bad_request
    end

    test "ai_bundle over the cap is 413 with a JSON error" do
      File.write(File.join(@workspace, "big.txt"), "a" * 7)
      with_max_bytes(2) { post "/mbeditor/ai_bundle", params: { paths: ["big.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" } }

      assert_response :content_too_large
      assert_match(/too large/, JSON.parse(response.body)["error"])
    end

    test "apply_patch check lists files and leaves disk alone" do
      post_patch(check: true)

      assert_response :success
      json = JSON.parse(response.body)
      assert json["ok"]
      assert_equal "a.txt", json["files"].first["path"]
      assert_equal "modified", json["files"].first["status"]
      assert_equal "one\ntwo\n", File.read(File.join(@workspace, "a.txt"))
    end

    test "apply_patch writes and broadcasts files_changed" do
      assert_broadcasts("mbeditor_editor", 1) { post_patch(check: false) }

      assert_response :success
      assert_equal "one\nTWO\n", File.read(File.join(@workspace, "a.txt"))
    end

    test "apply_patch check with a conflict is 200 ok:false with per-file outcomes" do
      post_patch(check: true, patch: PATCH.sub("-two", "-nope"))

      assert_response :success
      body = JSON.parse(response.body)
      assert_equal false, body["ok"]
      assert_equal "conflict", body["files"].first["outcome"]
      assert_match(/patch does not apply/, body["files"].first["error"])
    end

    test "apply_patch with a conflict is 422 unless skip_conflicts, which writes the rest" do
      File.write(File.join(@workspace, "b.txt"), "x\n")
      patch = PATCH.sub("-two", "-nope") + "diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+y\n"

      post_patch(check: false, patch: patch)
      assert_response :unprocessable_content
      assert_match(/did not apply/, JSON.parse(response.body)["error"])
      assert_equal "x\n", File.read(File.join(@workspace, "b.txt"))

      assert_broadcasts("mbeditor_editor", 1) { post_patch(check: false, patch: patch, skip_conflicts: true) }
      assert_response :success
      assert_equal({ "a.txt" => "conflict", "b.txt" => "clean" }, JSON.parse(response.body)["files"].to_h { |f| [f["path"], f["outcome"]] })
      assert_equal "y\n", File.read(File.join(@workspace, "b.txt"))
      assert_equal "one\ntwo\n", File.read(File.join(@workspace, "a.txt"))
    end

    test "apply_patch with no diff is still a 422 with an error" do
      post_patch(check: true, patch: "just prose")

      assert_response :unprocessable_content
      assert JSON.parse(response.body)["error"].present?
    end

    test "apply_patch without the client header is forbidden" do
      integration_session.post "/mbeditor/apply_patch", params: { patch: PATCH, check: false }, as: :json

      assert_equal 403, integration_session.response.status
      assert_equal "one\ntwo\n", File.read(File.join(@workspace, "a.txt"))
    end

    test "ai_bundle 404 names the relative path that was not found" do
      post "/mbeditor/ai_bundle", params: { paths: ["lib", "gone_dir"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :not_found
      assert_equal "Not found: gone_dir", JSON.parse(response.body)["error"]
    end

    test "archive 404 names the relative path that was not found" do
      get "/mbeditor/archive", params: { paths: ["gone_dir"] }

      assert_response :not_found
      assert_equal "Not found: gone_dir", JSON.parse(response.body)["error"]
    end

    test "ai_bundle never lists secrets with content" do
      File.write(File.join(@workspace, ".env"), "TOPSECRET=1\n")
      post "/mbeditor/ai_bundle", params: { paths: [".", "a.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :success
      refute_includes response.body, "TOPSECRET"
      assert_includes response.body, "- .env skipped (secret)"
    end

    test "ai_bundle error for an unreadable file carries no absolute path" do
      skip "root can read anything" if Process.uid.zero?
      full = File.join(@workspace, "locked.txt")
      File.write(full, "x")
      File.chmod(0, full)
      post "/mbeditor/ai_bundle", params: { paths: ["locked.txt"] }, as: :json, headers: { "X-Mbeditor-Client" => "1" }

      assert_response :unprocessable_content
      refute_includes response.body, @workspace
      assert_includes response.body, "locked.txt"
    ensure
      File.chmod(0o644, full) if full
    end

    test "raw sends a sandbox CSP and nosniff, and serves html as text" do
      File.write(File.join(@workspace, "page.html"), "<script>alert(1)</script>")
      get "/mbeditor/raw", params: { path: "page.html" }

      assert_response :success
      assert_equal "sandbox", response.headers["Content-Security-Policy"]
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      assert_equal "text/plain", response.media_type
    end

    test "raw keeps svg as an image but sandboxed, and html stays html as a download" do
      File.write(File.join(@workspace, "i.svg"), "<svg xmlns='http://www.w3.org/2000/svg'/>")
      File.write(File.join(@workspace, "page.html"), "<p>x</p>")
      get "/mbeditor/raw", params: { path: "i.svg" }

      assert_equal "image/svg+xml", response.media_type
      assert_equal "sandbox", response.headers["Content-Security-Policy"]

      get "/mbeditor/raw", params: { path: "page.html", download: "1" }

      assert_equal "text/html", response.media_type
      assert_equal "sandbox", response.headers["Content-Security-Policy"]
      assert_match(/attachment/, response.headers["Content-Disposition"])
    end

    test "apply_patch refuses a path in excluded_paths on check and on apply" do
      patch = "diff --git a/tmp/x.txt b/tmp/x.txt\nnew file mode 100644\n--- /dev/null\n+++ b/tmp/x.txt\n@@ -0,0 +1 @@\n+x\n"
      [true, false].each do |check|
        post_patch(check: check, patch: patch)

        assert_response :unprocessable_content
        assert_match(/tmp\/x\.txt/, JSON.parse(response.body)["error"])
        refute File.exist?(File.join(@workspace, "tmp", "x.txt"))
      end
    end

    test "apply_patch turns a git timeout into a clear error" do
      original = ProcessRunner.method(:call)
      ProcessRunner.define_singleton_method(:call) { |*, **| raise ProcessRunner::TimeoutError, "boom" }
      begin
        post_patch(check: true)
      ensure
        ProcessRunner.define_singleton_method(:call, original)
      end

      assert_response :unprocessable_content
      assert_match(/timed out/, JSON.parse(response.body)["error"])
    end

    test "import over the size cap is rejected with 413 before parsing" do
      post "/mbeditor/import", params: { on_conflict: "ask" },
                               headers: { "X-Mbeditor-Client" => "1", "CONTENT_LENGTH" => (EditorsController::IMPORT_MAX_TOTAL_BYTES + 10_000_000).to_s }

      assert_response :content_too_large
    end
  end
end
