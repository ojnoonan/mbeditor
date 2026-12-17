# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class PatchApplyServiceTest < ActiveSupport::TestCase
    def setup
      @dir = Dir.mktmpdir("mbeditor_patch_")
      system("git", "init", "-q", @dir, exception: true)
      File.write(File.join(@dir, "a.txt"), "one\ntwo\nthree\n")
    end

    def teardown
      FileUtils.rm_rf(@dir)
    end

    def apply(patch, check: false)
      PatchApplyService.new(@dir).call(patch, check: check)
    end

    def read(rel)
      File.read(File.join(@dir, rel))
    end

    MODIFY = <<~DIFF
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -1,3 +1,3 @@
       one
      -two
      +TWO
       three
    DIFF

    test "check lists files and writes nothing" do
      result = apply(MODIFY, check: true)

      assert_equal [{ path: "a.txt", added: 1, removed: 1, status: :modified, outcome: "clean" }], result[:files]
      assert result[:ok]
      assert_equal MODIFY, result[:patch]
      assert_equal "one\ntwo\nthree\n", read("a.txt")
    end

    test "apply writes the change" do
      apply(MODIFY)

      assert_equal "one\nTWO\nthree\n", read("a.txt")
    end

    test "strips surrounding prose and a markdown fence, and CRLF" do
      reply = "Sure, here it is:\r\n\r\n```diff\r\n#{MODIFY.gsub("\n", "\r\n")}```\r\n\r\nHope that helps."
      result = apply(reply)

      assert_equal "one\nTWO\nthree\n", read("a.txt")
      assert_equal MODIFY, result[:patch]
    end

    test "wrong hunk counts are recounted" do
      apply(MODIFY.sub("@@ -1,3 +1,3 @@", "@@ -1,9 +1,9 @@"))

      assert_equal "one\nTWO\nthree\n", read("a.txt")
    end

    test "a mixed-ending patch for a CRLF file is left alone" do
      File.binwrite(File.join(@dir, "w.txt"), "a\r\nb\r\n")
      patch = "diff --git a/w.txt b/w.txt\n--- a/w.txt\n+++ b/w.txt\n@@ -1,2 +1,2 @@\n a\r\n-b\r\n+B\r\n"
      apply(patch)

      assert_equal "a\r\nB\r\n".b, File.binread(File.join(@dir, "w.txt"))
    end

    test "creates and deletes files" do
      create = "diff --git a/n.txt b/n.txt\nnew file mode 100644\n--- /dev/null\n+++ b/n.txt\n@@ -0,0 +1 @@\n+hi\n"
      result = apply(create)
      assert_equal [{ path: "n.txt", added: 1, removed: 0, status: :created, outcome: "clean" }], result[:files]
      assert_equal "hi\n", read("n.txt")

      delete = "diff --git a/a.txt b/a.txt\ndeleted file mode 100644\n--- a/a.txt\n+++ /dev/null\n@@ -1,3 +0,0 @@\n-one\n-two\n-three\n"
      result = apply(delete)
      assert_equal :deleted, result[:files].first[:status]
      refute File.exist?(File.join(@dir, "a.txt"))
    end

    test "a create, delete and modify in one patch check cleanly then apply" do
      File.write(File.join(@dir, "gone.txt"), "bye\n")
      patch = <<~DIFF
        diff --git a/new.txt b/new.txt
        new file mode 100644
        --- /dev/null
        +++ b/new.txt
        @@ -0,0 +1,2 @@
        +hello
        +world
        diff --git a/gone.txt b/gone.txt
        deleted file mode 100644
        --- a/gone.txt
        +++ /dev/null
        @@ -1 +0,0 @@
        -bye
        #{MODIFY.chomp}
      DIFF

      checked = apply(patch, check: true)
      assert_equal({ "new.txt" => :created, "gone.txt" => :deleted, "a.txt" => :modified },
                   checked[:files].to_h { |f| [f[:path], f[:status]] })
      refute File.exist?(File.join(@dir, "new.txt"))
      assert File.exist?(File.join(@dir, "gone.txt"))
      assert_equal "one\ntwo\nthree\n", read("a.txt")

      apply(patch)
      assert_equal "hello\nworld\n", read("new.txt")
      refute File.exist?(File.join(@dir, "gone.txt"))
      assert_equal "one\nTWO\nthree\n", read("a.txt")
    end

    test "reports a rename" do
      rename = "diff --git a/a.txt b/b.txt\nsimilarity index 100%\nrename from a.txt\nrename to b.txt\n"
      result = apply(rename)

      assert_equal :renamed, result[:files].first[:status]
      assert_equal "b.txt", result[:files].first[:path]
      assert_equal "a.txt", result[:files].first[:from]
      assert File.exist?(File.join(@dir, "b.txt"))
    end

    test "rejects parent-directory and .git paths" do
      config_before = File.read(File.join(@dir, ".git", "config"))
      ["../x", ".git/config", "sub/.git/hooks/pre-commit"].each do |path|
        patch = "diff --git a/#{path} b/#{path}\nnew file mode 100644\n--- /dev/null\n+++ b/#{path}\n@@ -0,0 +1 @@\n+x\n"
        assert_raises(PatchApplyService::Error, path) { apply(patch) }
      end
      refute File.exist?(File.join(@dir, "..", "x"))
      assert_equal config_before, File.read(File.join(@dir, ".git", "config"))
    end

    test "a failing hunk returns git's stderr" do
      bad = MODIFY.sub("-two", "-nope")
      result = apply(bad, check: true)

      refute result[:ok]
      assert_equal "conflict", result[:files].first[:outcome]
      assert_match(/a\.txt/, result[:files].first[:error])
      assert_match(/patch does not apply/, result[:files].first[:error])
      err = assert_raises(PatchApplyService::Error) { apply(bad) }
      assert_match(/patch does not apply/, err.message)
    end

    test "no diff in the text is an error" do
      assert_raises(PatchApplyService::Error) { apply("just prose") }
    end

    test "oversized patch is refused" do
      assert_raises(PatchApplyService::Error) { apply("x" * (PatchApplyService::MAX_PATCH_BYTES + 1)) }
    end

    test "workspace below the repository root resolves paths relative to it" do
      sub = File.join(@dir, "sub")
      FileUtils.mkdir_p(sub)
      File.write(File.join(sub, "x.txt"), "a\nb\n")
      patch = "diff --git a/x.txt b/x.txt\n--- a/x.txt\n+++ b/x.txt\n@@ -1,2 +1,2 @@\n a\n-b\n+B\n"
      result = PatchApplyService.new(sub).call(patch, check: false)

      assert_equal "x.txt", result[:files].first[:path]
      assert_equal "a\nB\n", File.read(File.join(sub, "x.txt"))
    end

    test "works outside any git repository" do
      Dir.mktmpdir("mbeditor_norepo_") do |plain|
        File.write(File.join(plain, "a.txt"), "one\ntwo\nthree\n")
        PatchApplyService.new(plain).call(MODIFY, check: false)

        assert_equal "one\nTWO\nthree\n", File.read(File.join(plain, "a.txt"))
      end
    end

    test "refuses a patch that creates a symlink" do
      ["new file mode 120000", "new mode 120000"].each do |line|
        patch = "diff --git a/ln b/ln\n#{line}\n--- /dev/null\n+++ b/ln\n@@ -0,0 +1 @@\n+/etc/passwd\n"
        err = assert_raises(PatchApplyService::Error, line) { apply(patch) }

        assert_match(/symbolic link/, err.message)
      end
      refute File.symlink?(File.join(@dir, "ln"))
    end

    test "blocked paths are refused on check and apply, naming the path" do
      patch = "diff --git a/tmp/x.txt b/tmp/x.txt\nnew file mode 100644\n--- /dev/null\n+++ b/tmp/x.txt\n@@ -0,0 +1 @@\n+x\n"
      [true, false].each do |check|
        err = assert_raises(PatchApplyService::Error) do
          PatchApplyService.new(@dir).call(patch, check: check, blocked: ->(rel) { rel.start_with?("tmp/") })
        end

        assert_includes err.message, "tmp/x.txt"
      end
      refute File.exist?(File.join(@dir, "tmp"))
    end

    test "every fenced diff block in a reply is applied" do
      File.write(File.join(@dir, "b.txt"), "x\n")
      reply = "First:\n```diff\n#{MODIFY}```\nand then\n```diff\n" \
              "diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+y\n```\nDone.\n"
      result = apply(reply)

      assert_equal %w[a.txt b.txt], result[:files].map { |f| f[:path] }
      assert_equal "one\nTWO\nthree\n", read("a.txt")
      assert_equal "y\n", read("b.txt")
    end

    test "a CRLF mismatch fails with a hint and writes nothing" do
      File.binwrite(File.join(@dir, "a.txt"), "one\r\ntwo\r\nthree\r\n")
      err = assert_raises(PatchApplyService::Error) { apply(MODIFY) }

      assert_match(/does not apply/, err.message)
      assert_match(/line endings or trailing newline differ/, err.message)
      assert_equal "one\r\ntwo\r\nthree\r\n", File.binread(File.join(@dir, "a.txt"))
    end

    test "a genuine mismatch gets no whitespace hint" do
      err = assert_raises(PatchApplyService::Error) { apply(MODIFY.sub("-two", "-nope")) }

      refute_match(/line endings/, err.message)
    end

    test "a headerless two-file patch applies when --recount would misread it" do
      File.write(File.join(@dir, "b.txt"), "x\n")
      patch = "--- a/a.txt\n+++ b/a.txt\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n" \
              "--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+y\n"
      apply(patch)

      assert_equal "one\nTWO\nthree\n", read("a.txt")
      assert_equal "y\n", read("b.txt")
    end

    test "a content line starting with -- does not break the patch under recount" do
      File.write(File.join(@dir, "m.md"), "x\n-- y\nz\n")
      patch = "diff --git a/m.md b/m.md\n--- a/m.md\n+++ b/m.md\n@@ -1,3 +1,3 @@\n x\n--- y\n+++ w\n z\n"
      apply(patch)

      assert_equal "x\n++ w\nz\n", read("m.md")
    end

    test "non-ASCII created paths come back unquoted with their created status" do
      patch = "diff --git a/café.txt b/café.txt\nnew file mode 100644\n--- /dev/null\n+++ b/café.txt\n@@ -0,0 +1 @@\n+x\n"
      result = apply(patch, check: true)

      assert_equal [["café.txt", :created]], result[:files].map { |f| [f[:path], f[:status]] }
    end

    def sandbox_diff(base, edited, path: "a.txt")
      Dir.mktmpdir("mbeditor_sandbox_") do |sb|
        system("git", "init", "-q", sb, exception: true)
        File.binwrite(File.join(sb, path), base)
        system("git", "-C", sb, "add", "-A", exception: true)
        system("git", "-C", sb, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "b", exception: true)
        File.binwrite(File.join(sb, path), edited)
        `git -C #{sb} diff --full-index`
      end
    end

    def store(content)
      AiBlobStore.new(@dir).put(content)
    end

    def outcomes(result)
      result[:files].to_h { |f| [f[:path], f[:outcome]] }
    end

    test "a patch already applied is reported and never written" do
      apply(MODIFY)
      File.write(File.join(@dir, "a.txt"), "one\nTWO\nthree\n")
      before = File.mtime(File.join(@dir, "a.txt"))

      result = apply(MODIFY)

      assert result[:ok]
      assert_equal({ "a.txt" => "already_applied" }, outcomes(result))
      assert_equal before, File.mtime(File.join(@dir, "a.txt"))
    end

    test "skipping patch 1 of a series does not break patch 2 once the queue is learned" do
      base = (1..10).map { |n| "l#{n}\n" }.join
      one = base.sub("l6\n", "L6\n")
      two = one.sub("l8\n", "L8\n")
      p1 = sandbox_diff(base, one)
      p2 = sandbox_diff(one, two)
      File.write(File.join(@dir, "a.txt"), base)
      store(base)

      svc = PatchApplyService.new(@dir)
      assert_equal({ "a.txt" => "conflict" }, outcomes(svc.call(p2, check: true)))
      2.times { [p2, p1].each { |p| svc.learn(p) } }
      svc.learn(p1)
      result = svc.call(p2, check: false)

      assert result[:ok]
      assert_equal({ "a.txt" => "merged" }, outcomes(result))
      assert_equal base.sub("l8\n", "L8\n"), read("a.txt")
    end

    test "a learned base that overlaps local edits reports a conflict and leaves the file alone" do
      base = (1..10).map { |n| "l#{n}\n" }.join
      one = base.sub("l6\n", "L6\n")
      two = one.sub("L6\n", "LL6\n")
      p1 = sandbox_diff(base, one)
      p2 = sandbox_diff(one, two)
      File.write(File.join(@dir, "a.txt"), base.sub("l6\n", "mine\n"))
      store(base)
      svc = PatchApplyService.new(@dir)
      svc.learn(p1)
      svc.learn(p2)

      result = svc.call(p2, check: true)

      refute result[:ok]
      assert_equal({ "a.txt" => "conflict" }, outcomes(result))
      assert_equal base.sub("l6\n", "mine\n"), read("a.txt")
    end

    test "a file edited elsewhere is 3-way merged against the stored base" do
      base = "one\ntwo\nthree\n"
      store(base)
      patch = sandbox_diff(base, "ONE\ntwo\nthree\n")
      File.write(File.join(@dir, "a.txt"), "one\ntwo\nTHREE\n")

      result = apply(patch, check: true)
      assert result[:ok]
      assert_equal({ "a.txt" => "merged" }, outcomes(result))
      assert_equal "one\ntwo\nTHREE\n", read("a.txt")

      apply(patch)
      assert_equal "ONE\ntwo\nTHREE\n", read("a.txt")
    end

    test "the patch's result is stored so a later diff on top of it finds its base" do
      base = "one\ntwo\nthree\n"
      store(base)
      target = "ONE\ntwo\nthree\n"
      File.write(File.join(@dir, "a.txt"), "one\ntwo\nTHREE\n")
      apply(sandbox_diff(base, target))

      assert_equal target, AiBlobStore.new(@dir).find(AiBlobStore.sha(target))
    end

    test "a merged patch re-applied on top of its own result is already_applied" do
      base = "one\ntwo\nthree\n"
      store(base)
      patch = sandbox_diff(base, "one\ntwo\nNEW\nthree\n")
      File.write(File.join(@dir, "a.txt"), "ONE\ntwo\nthree\n")
      apply(patch)
      assert_equal "ONE\ntwo\nNEW\nthree\n", read("a.txt")

      assert_equal({ "a.txt" => "already_applied" }, outcomes(apply(patch, check: true)))
    end

    test "a hand-edit that equals the patch's result is already_applied" do
      base = "one\ntwo\nthree\n"
      store(base)
      File.write(File.join(@dir, "a.txt"), "ONE\ntwo\nthree\n")
      patch = sandbox_diff(base, "ONE\ntwo\nthree\n")

      assert_equal({ "a.txt" => "already_applied" }, outcomes(apply(patch, check: true)))
    end

    test "overlapping edits are a conflict naming the file and line, and nothing is written" do
      base = "one\ntwo\nthree\n"
      store(base)
      patch = sandbox_diff(base, "ONE\ntwo\nthree\n")
      File.write(File.join(@dir, "a.txt"), "UNO\ntwo\nthree\n")

      result = apply(patch, check: true)
      refute result[:ok]
      assert_equal "conflict", result[:files].first[:outcome]
      assert_match(/a\.txt.*line 1\b/, result[:files].first[:error])

      err = assert_raises(PatchApplyService::Error) { apply(patch) }
      assert_match(/a\.txt/, err.message)
      assert_equal "UNO\ntwo\nthree\n", read("a.txt")
      refute_match(/<<<<<<<|>>>>>>>/, read("a.txt"))
    end

    test "a changed file with an unknown base is a conflict that says so" do
      patch = sandbox_diff("one\ntwo\nthree\n", "ONE\ntwo\nthree\n")
      File.write(File.join(@dir, "a.txt"), "one\ntwo\nTHREE\n")

      f = apply(patch, check: true)[:files].first
      assert_equal "conflict", f[:outcome]
      assert_match(/patch does not apply/, f[:error])
      assert_match(/does not know the base/, f[:error])
    end

    test "a created file that already holds the patch's content is already_applied, other content is a conflict" do
      create = "diff --git a/n.txt b/n.txt\nnew file mode 100644\n--- /dev/null\n+++ b/n.txt\n@@ -0,0 +1 @@\n+hi\n"
      File.write(File.join(@dir, "n.txt"), "hi\n")
      assert_equal({ "n.txt" => "already_applied" }, outcomes(apply(create, check: true)))

      File.write(File.join(@dir, "n.txt"), "other\n")
      result = apply(create, check: true)
      assert_equal({ "n.txt" => "conflict" }, outcomes(result))
      refute result[:ok]
    end

    test "skip_conflicts writes the rest and leaves conflicts and applied files alone" do
      File.write(File.join(@dir, "b.txt"), "x\n")
      File.write(File.join(@dir, "c.txt"), "keep\n")
      base = "one\ntwo\nthree\n"
      store(base)
      File.write(File.join(@dir, "a.txt"), "UNO\ntwo\nthree\n")
      File.write(File.join(@dir, "d.txt"), "d1\nd2\nd3\n")
      store("d1\nd2\nd3\n")
      patch = sandbox_diff(base, "ONE\ntwo\nthree\n") +
              "diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+y\n" \
              "diff --git a/c.txt b/c.txt\n--- a/c.txt\n+++ b/c.txt\n@@ -1 +1 @@\n-old\n+keep\n" +
              sandbox_diff("d1\nd2\nd3\n", "D1\nd2\nd3\n", path: "d.txt")
      File.write(File.join(@dir, "d.txt"), "d1\nd2\nD3\n")

      err = assert_raises(PatchApplyService::Error) { apply(patch) }
      assert_match(/1 file/, err.message)
      assert_equal "x\n", read("b.txt")
      assert_equal "d1\nd2\nD3\n", read("d.txt")

      result = PatchApplyService.new(@dir).call(patch, check: false, skip_conflicts: true)

      refute result[:ok]
      assert_equal({ "a.txt" => "conflict", "b.txt" => "clean", "c.txt" => "already_applied", "d.txt" => "merged" }, outcomes(result))
      assert_equal "UNO\ntwo\nthree\n", read("a.txt")
      assert_equal "y\n", read("b.txt")
      assert_equal "keep\n", read("c.txt")
      assert_equal "D1\nd2\nD3\n", read("d.txt")
    end

    test "a merged path is refused when blocked, before anything is written" do
      base = "one\ntwo\nthree\n"
      store(base)
      File.write(File.join(@dir, "a.txt"), "one\ntwo\nTHREE\n")

      assert_raises(PatchApplyService::Error) do
        PatchApplyService.new(@dir).call(sandbox_diff(base, "ONE\ntwo\nthree\n"), check: false, blocked: ->(rel) { rel == "a.txt" })
      end
      assert_equal "one\ntwo\nTHREE\n", read("a.txt")
    end

    test "a merge never writes through a symlink" do
      base = "one\ntwo\nthree\n"
      store(base)
      outside = File.join(Dir.mktmpdir("mbeditor_out_"), "t.txt")
      File.write(outside, "one\ntwo\nTHREE\n")
      File.delete(File.join(@dir, "a.txt"))
      File.symlink(outside, File.join(@dir, "a.txt"))

      assert_raises(PatchApplyService::Error) { apply(sandbox_diff(base, "ONE\ntwo\nthree\n")) }
      assert_equal "one\ntwo\nTHREE\n", File.read(outside)
    end

    test "a patch that applies as a whole stays on the fast path with every file clean" do
      result = apply(MODIFY + "diff --git a/n.txt b/n.txt\nnew file mode 100644\n--- /dev/null\n+++ b/n.txt\n@@ -0,0 +1 @@\n+hi\n")

      assert_equal %w[clean clean], result[:files].map { |f| f[:outcome] }
      assert result[:ok]
    end

    test "a clean apply keeps its result, so the next diff in the chat can be merged" do
      base = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"
      File.write(File.join(@dir, "a.txt"), base)
      store(base)
      v2 = "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n"
      apply(sandbox_diff(base, v2))
      File.write(File.join(@dir, "a.txt"), "ONE\ntwo\nthree\nfour\nFIVE\nsix\nseven\n")

      result = apply(sandbox_diff(v2, "ONE\nTWO\nthree\nfour\nfive\nsix\nseven\n"))

      assert_equal({ "a.txt" => "merged" }, outcomes(result))
      assert_equal "ONE\nTWO\nthree\nfour\nFIVE\nsix\nseven\n", read("a.txt")
    end

    test "export_branches is empty on the export branch, filled elsewhere, empty with no manifest" do
      id = AiBlobStore.sha(File.read(File.join(@dir, "a.txt")))
      patch = MODIFY.sub("--- a/a.txt", "index #{id[0, 7]}..#{'b' * 7} 100644\n--- a/a.txt")
      assert_equal [], apply(patch, check: true)[:export_branches]

      AiBlobStore.new(@dir).put(File.read(File.join(@dir, "a.txt")))
      AiBlobStore.new(@dir).record_branch([id], "feature/x")
      git = %w[git -c user.name=t -c user.email=t@t -C] + [@dir]
      system(*git, "add", ".", exception: true)
      system(*git, "commit", "-qm", "x", exception: true)
      system(*git, "checkout", "-qB", "main", exception: true)
      assert_equal ["feature/x"], apply(patch, check: true)[:export_branches]
      system(*git, "checkout", "-qB", "feature/x", exception: true)
      assert_equal [], apply(patch, check: true)[:export_branches]
    end
  end
end
