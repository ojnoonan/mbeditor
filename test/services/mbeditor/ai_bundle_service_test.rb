# frozen_string_literal: true

require "test_helper"
require "open3"

module Mbeditor
  class AiBundleServiceTest < ActiveSupport::TestCase
    def setup
      @dir = Dir.mktmpdir("mbeditor_bundle_")
      Mbeditor.configuration.excluded_paths = %w[.git tmp]
    end

    def teardown
      FileUtils.rm_rf(@dir)
      Mbeditor.configuration.excluded_paths = Configuration.new.excluded_paths
      Mbeditor.configuration.ai_bundle_exclude = Configuration.new.ai_bundle_exclude
    end

    def put(rel, content)
      full = File.join(@dir, rel)
      FileUtils.mkdir_p(File.dirname(full))
      File.binwrite(full, content)
      full
    end

    def prompt_for(parts, name)
      dir = File.join(Dir.mktmpdir("mbeditor_prompt_"), name)
      FileUtils.mkdir_p(dir)
      AiBundleService.new(dir).prompt(parts)
    end

    def git_repo(branch)
      system("git", "init", "-q", "-b", branch, @dir, exception: true)
      put("seed.txt", "x\n")
      system("git", "-C", @dir, "add", "-A", exception: true)
      system("git", "-C", @dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "init", exception: true)
    end

    def build(*rels, split: false)
      AiBundleService.new(@dir).build(rels.map { |r| File.expand_path(r, @dir) }, split: split)
    end

    test "renders instructions, index and marker-delimited byte-exact files" do
      put("app/a.rb", "puts 1\n")
      md = build("app")[:data]

      assert_includes md, "# #{File.basename(@dir)}"
      assert_includes md, "STOP. Do not read, open, print or summarise this file."
      assert_includes md, AiBundleService.new(@dir).header
      assert_includes md, "- app/a.rb (1 lines, 7 bytes)"
      assert_includes md, "=== FILE: app/a.rb (1 lines) ===\nputs 1\n=== END FILE: app/a.rb ===\n"
      refute_includes md, "```ruby"
    end

    test "with no prompt file the default is used and nothing is written" do
      put("a.rb", "1\n")
      md = build("a.rb")[:data]

      assert_includes md, AiBundleService::DEFAULT_INSTRUCTIONS
      assert_includes md, AiBundleService::PROTOCOL
      assert_includes md, AiBundleService::DIFF_RULES
      refute File.exist?(File.join(@dir, "docs"))
      refute File.exist?(File.join(@dir, AiBundleService::PROMPT_FILE))
    end

    test "the tmp prompt file replaces the default instructions verbatim" do
      put(AiBundleService::PROMPT_FILE, "Then:\n- Be custom.\n\n  \n")
      put("a.rb", "1\n")
      md = build("a.rb")[:data]

      assert_includes md, "- Be custom.\n\n"
      refute_includes md, AiBundleService::DEFAULT_INSTRUCTIONS
      assert_includes md, AiBundleService::PROTOCOL
      assert_includes md, 'BUNDLE = "/mnt/data/'
    end

    test "save_instructions writes tmp only and round-trips" do
      svc = AiBundleService.new(@dir)
      svc.save_instructions("- Mine.\n")

      assert_equal "- Mine.", svc.instructions
      assert_equal "- Mine.\n", File.read(File.join(@dir, AiBundleService::PROMPT_FILE))
      refute File.exist?(File.join(@dir, "docs"))
      assert_includes svc.prompt, "- Mine."
    end

    test "save_instructions refuses text over the cap" do
      assert_raises(AiBundleService::LimitExceededError) do
        AiBundleService.new(@dir).save_instructions("x" * (AiBundleService::MAX_PROMPT_BYTES + 1))
      end
      refute File.exist?(File.join(@dir, AiBundleService::PROMPT_FILE))
    end

    test "the legacy docs file is read when tmp has none, and tmp wins when present" do
      put(AiBundleService::LEGACY_PROMPT_FILE, "- Legacy mine.\n")

      assert_equal "- Legacy mine.", AiBundleService.new(@dir).instructions
      put(AiBundleService::PROMPT_FILE, "- Tmp mine.\n")
      assert_equal "- Tmp mine.", AiBundleService.new(@dir).instructions
      assert_equal "- Legacy mine.\n", File.read(File.join(@dir, AiBundleService::LEGACY_PROMPT_FILE))
    end

    test "the protocol commits before it writes the patch and never defers the commit to after the reply" do
      prompt = prompt_for(1, "proj")

      assert_operator prompt.index("commit -qm reply"), :<, prompt.index("diff --full-index HEAD~1 HEAD")
      assert_includes prompt, "git -C project status --porcelain"
      assert_includes prompt, "mbeditor-N.patch"
      assert_operator prompt.index('reply "no changes"'), :<, prompt.index("diff --full-index HEAD~1 HEAD")
      refute_match(/probably dead|NO LIVE/, prompt)
      refute_includes prompt, "After replying"
      assert_operator prompt.index(AiBundleService::PROTOCOL), :<, prompt.index(AiBundleService::DEFAULT_INSTRUCTIONS)
    end

    test "the protocol asks for full-index patch files, never retyped, and a precise failure report" do
      prompt = prompt_for(1, "proj")

      assert_includes prompt, "git -C project diff --full-index HEAD~1 HEAD"
      assert_includes prompt, "Always save it as /mnt/data/mbeditor-N.patch and give it as a download. Never retype or paste a patch in chat"
      assert_includes prompt, "ask me for the error the editor showed"
      refute_includes prompt, "paste it byte-for-byte"
    end

    test "the typed prompt stays short" do
      assert_operator prompt_for(1, "proj").length, :<, 6600
    end

    test "a never-edited legacy seed reads as the default, an edited one is kept, and docs is never written" do
      put(AiBundleService::LEGACY_PROMPT_FILE, "#{AiBundleService::LEGACY_DEFAULT}\n")

      assert_equal AiBundleService::DEFAULT_INSTRUCTIONS, AiBundleService.new(@dir).instructions
      assert_equal "#{AiBundleService::LEGACY_DEFAULT}\n", File.read(File.join(@dir, AiBundleService::LEGACY_PROMPT_FILE))

      edited = "#{AiBundleService::LEGACY_DEFAULT}\n- Mine.\n"
      put(AiBundleService::LEGACY_PROMPT_FILE, edited)

      assert_equal edited.rstrip, AiBundleService.new(@dir).instructions
      assert_equal edited, File.read(File.join(@dir, AiBundleService::LEGACY_PROMPT_FILE))
    end

    test "a never-edited legacy seed with CRLF endings and a BOM still reads as the default" do
      put(AiBundleService::LEGACY_PROMPT_FILE, "\uFEFF#{AiBundleService::LEGACY_DEFAULT.gsub("\n", "\r\n")}\r\n")

      assert_equal AiBundleService::DEFAULT_INSTRUCTIONS, AiBundleService.new(@dir).instructions
    end

    test "the tools block rides in part 1 only, before the first file, and holds no marker line" do
      assert_empty AiBundleService::MBTOOLS.lines.grep(/^===/)
      seed_parts
      result = with_max_bytes(500) { build(".", split: true) }
      first, second = zip_members(result[:data]).values if system("python3", "--version", out: File::NULL, err: File::NULL)
      skip "python3 not installed" unless first

      assert_operator first.index("=== TOOLS: mbtools.py ==="), :<, first.index(/^=== FILE: /)
      refute_match(/^=== TOOLS/, second)
    end

    test "the bundle name carries one local date-time stamp per instance" do
      svc = AiBundleService.new(File.join(Dir.mktmpdir("mbeditor_stamp_"), "proj"))

      assert_match(/\Aproj-\d{8}-\d{4}\.md\z/, svc.bundle_name)
      assert_equal svc.bundle_name, svc.bundle_name
      assert_equal svc.bundle_name.sub(/\.md\z/, ".zip"), AiBundleService.zip_filename(svc.bundle_name)
    end

    def name_for(template, dir = @dir)
      AiBundleService.new(dir, name: template).bundle_name
    end

    test "the default name is {project}-{branch}-{timestamp}.md, the branch being the current one" do
      git_repo("feature/x")

      assert_match(/\A#{Regexp.escape(File.basename(@dir))}-feature-x-\d{8}-\d{4}\.md\z/, name_for(nil))
      assert_equal name_for(nil), name_for("  ")
    end

    test "every placeholder is substituted and each value made filename-safe" do
      git_repo("release/1.2")
      assert_match(/\A#{Regexp.escape(File.basename(@dir))}-release-1\.2-\d{8}-\d{4}-\d{8}-\d{4}\.md\z/,
                   name_for("{project}-{branch}-{date}-{time}-{timestamp}"))
      assert_equal "#{File.basename(@dir)}.md", name_for("{project}")
      assert_match(/\Aa-\d{8}\.md\z/, name_for("a-{date}"))
      assert_match(/\Aa-\d{4}\.md\z/, name_for("a {time}"))
      assert_match(/\Aa-\d{8}-\d{4}\.md\z/, name_for("a/{timestamp}"))
    end

    test "an empty branch leaves no double dash and a blank result falls back" do
      assert_match(/\Aproj-\d{8}-\d{4}\.md\z/, name_for("{project}-{branch}-{timestamp}", File.join(Dir.mktmpdir("mbeditor_nogit_"), "proj")))
      assert_equal "bundle.md", name_for("///")
      assert_equal "bundle.md", name_for("{branch}", File.join(Dir.mktmpdir("mbeditor_nogit_"), "proj"))
    end

    test "a detached HEAD leaves the branch out" do
      git_repo("main")
      system("git", "-C", @dir, "checkout", "-q", "--detach", exception: true)

      assert_equal "#{File.basename(@dir)}-x.md", name_for("{project}-{branch}-x")
    end

    test "an unknown placeholder becomes literal safe text" do
      assert_equal "a-nope-b.md", name_for("a-{nope}-b")
      assert_equal "my-app.md", name_for("my app")
    end

    test "the stamp is taken once per instance, and part and zip names follow it" do
      svc = AiBundleService.new(@dir)

      assert_equal svc.bundle_name, svc.bundle_name
      assert_equal svc.bundle_name.sub(/\.md\z/, "-1-of-2.md"), AiBundleService.part_filename(svc.bundle_name, 1, 2)
      assert_equal svc.bundle_name.sub(/\.md\z/, ".zip"), AiBundleService.zip_filename(svc.bundle_name)
    end

    test "earlier bundles saved in the workspace root are not bundled again" do
      base = File.basename(@dir)
      git_repo("main")
      ["#{base}-main-20200101-0900.md", "#{base}-main-20200101-0900 (1).md", "#{base}-main-20200101-0900.zip",
       "#{base}-main-20200101-0900-1-of-2.md", "#{base}-other-20200101-0900.md",
       "#{base}-20200101-0900.md", "#{base}-bundle-20200101-0900.md"].each { |n| put(n, "old\n") }
      put("sub/#{base}-main-20200101-0900.md", "keep\n")
      put("#{base}-notes.md", "keep\n")
      put("#{base}-main-notes.md", "keep\n")
      put("#{base}-main.md", "keep\n")
      put("ok.txt", "hi\n")

      assert_equal %W[ok.txt #{base}-main-notes.md #{base}-main.md #{base}-notes.md seed.txt sub/#{base}-main-20200101-0900.md].sort,
                   files_in(build(".")[:data]).sort
    end

    test "earlier bundles are recognised under a custom template" do
      put("proj-20200101-0900.md", "old\n")
      put("proj-v2.md", "old\n")
      put("README.md", "keep\n")
      put("ok.txt", "hi\n")
      put("proj-plain.md", "keep\n")

      assert_equal %w[README.md ok.txt proj-plain.md proj-v2.md], files_in(AiBundleService.new(@dir, name: "proj-{timestamp}").build([@dir])[:data]).sort
      assert_equal %w[README.md ok.txt proj-20200101-0900.md proj-plain.md], files_in(AiBundleService.new(@dir, name: "proj-v2").build([@dir])[:data]).sort
    end

    test "a build stores each included file as a git blob, skips ones already there, and not binaries" do
      put("a.txt", "one\n")
      put("bin.dat", "a\0b")
      build("a.txt", "bin.dat")
      store = File.join(@dir, AiBlobStore::DIR)
      sha = Digest::SHA1.hexdigest("blob 4\0one\n")

      assert_equal [sha], Dir.children(store)
      assert_equal "one\n", File.read(File.join(store, sha))
      assert_nothing_raised { build("a.txt") }
      assert_equal [sha], Dir.children(store)
    end

    test "prompt-only planning writes no blobs" do
      put("a.txt", "one\n")
      AiBundleService.new(@dir).plan([File.join(@dir, "a.txt")])

      refute File.exist?(File.join(@dir, AiBlobStore::DIR))
    end

    test "the prompt file is neither a FILE section nor an index entry" do
      put("a.rb", "1\n")
      put("docs/other.md", "hi\n")
      put(AiBundleService::PROMPT_FILE, "x\n")
      put(AiBundleService::LEGACY_PROMPT_FILE, "y\n")
      md = build("a.rb", AiBundleService::PROMPT_FILE, AiBundleService::LEGACY_PROMPT_FILE)[:data]

      assert_includes md, "=== FILE: docs/other.md"
      refute_includes md, "mbeditor-ai-prompt.md"
    end

    test "branch line follows STOP in the bundle and heads the prompt in a git workspace" do
      git_repo("feat/x")
      line = "Branch: `feat/x`. Do all work for this branch."

      assert_includes build("seed.txt")[:data], "#{AiBundleService::STOP}\n\n#{line}"
      assert AiBundleService.new(@dir).prompt.start_with?(line)
    end

    test "no branch line outside a git repo" do
      put("a.rb", "1\n")

      refute_includes build("a.rb")[:data], "Branch:"
      refute_includes AiBundleService.new(@dir).prompt, "Branch:"
    end

    test "prompt names the file, carries the shared snippet and rules, and ends with TASK" do
      prompt = prompt_for(1, "proj")

      assert_match(/`proj-\d{8}-\d{4}\.md` is a large source bundle\. Do not open, read or print it directly\./, prompt)
      assert_match(%r{BUNDLE = "/mnt/data/proj-\d{8}-\d{4}\.md"}, prompt)
      assert_includes prompt, AiBundleService::UNPACK_SNIPPET.lines.drop(1).join
      assert_includes prompt, AiBundleService::DIFF_RULES
      assert_includes prompt, AiBundleService::PROTOCOL
      assert_includes prompt, AiBundleService::DEFAULT_INSTRUCTIONS
      assert prompt.end_with?("\nTASK: ")
      put("t.txt", "secret-content\n")
      refute_includes prompt, "secret-content"
      assert_includes build("t.txt")[:data], AiBundleService::DIFF_RULES
    end

    test "a file without a final newline is flagged no-eol and gets one" do
      put("t.txt", "tail")

      assert_includes build("t.txt")[:data], "=== FILE: t.txt (1 lines no-eol) ===\ntail\n=== END FILE: t.txt ===\n"
    end

    test "binary files are skipped and listed" do
      put("img.bin", "ab\0cd")
      put("ok.txt", "hi\n")
      result = build("img.bin", "ok.txt")

      assert_equal 1, result[:files]
      assert_includes result[:data], "- img.bin skipped (binary or not UTF-8, 5 Bytes)"
      refute_includes result[:data], "=== FILE: img.bin"
    end

    test "lock, minified and map files are skipped but indexed with their size" do
      %w[package-lock.json yarn.lock pnpm-lock.yaml app.min.js app.min.css app.js.map].each { |n| put(n, "x" * 2048) }
      put("app.js", "ok\n")
      result = build(".")

      assert_equal 1, result[:files]
      %w[package-lock.json yarn.lock pnpm-lock.yaml app.js.map].each do |n|
        assert_includes result[:data], "- #{n} skipped (generated, 2 KB)"
      end
      assert_includes result[:data], "- 2 third-party library or minified files skipped ("
      assert_equal ["app.js"], result[:data].scan(/^=== FILE: (\S+)/).flatten
    end

    test "Gemfile, Gemfile.lock and gemspecs are bundled" do
      %w[Gemfile Gemfile.lock x.gemspec].each { |n| put(n, "a\n") }

      assert_equal 3, build(".")[:files]
    end

    test "third-party library files are counted in one line, not bundled or listed" do
      Mbeditor.configuration.ai_bundle_exclude = [] # vendor/ would otherwise be "excluded by config"
      put("vendor/assets/javascripts/react.js", "lib\n")
      put("public/packs/app-1.js", "lib\n")
      put("public/vite-dev/a.js", "lib\n")
      put("app/assets/builds/x.js", "lib\n")
      put("app/jquery-3.6.0.min.js", "lib\n")
      put("app/react-dom.production.min.js", "lib\n")
      put("app/d3.v7.js", "lib\n")
      put("app/assets/javascripts/react/components/x.js", "lib\n")
      put("app/assets/javascripts/bundle.js", "#{"a" * 3000}\n")
      put("app/assets/javascripts/long_data.rb", "#{"a" * 3000}\n")
      %w[chart_controller.js reactions.js chart-utils.js reactor.js].each { |n| put("app/#{n}", "ok\n") }
      result = build(".")

      assert_equal 5, result[:files]
      assert_includes result[:data], "- 9 third-party library or minified files skipped ("
      refute_includes result[:data], "=== FILE: vendor/"
      refute_includes result[:data], "react-dom.production"
      assert_includes result[:data], "=== FILE: app/chart_controller.js"
    end

    test "docs come first: root md, docs/**, AGENTS.md before CLAUDE.md, even when not selected" do
      put("AGENTS.md", "a\n")
      put("CLAUDE.md", "c\n")
      put("README.md", "r\n")
      put("docs/z.md", "z\n")
      put("docs/a/b.md", "b\n")
      put("docs/img.png", "x\n")
      put("app/a.rb", "x\n")
      put("app/CLAUDE.md", "n\n")
      md = build("app")[:data]

      order = md.scan(/^=== FILE: (\S+)/).flatten
      assert_equal %w[AGENTS.md CLAUDE.md README.md app/CLAUDE.md docs/a/b.md docs/z.md app/a.rb], order
    end

    test "docs are not duplicated when selected and the bundle's own name is left out" do
      put("README.md", "r\n")
      put("#{File.basename(@dir)}-20200101-0900.md", "old\n")

      assert_equal %w[README.md], build(".")[:data].scan(/^=== FILE: (\S+)/).flatten
    end

    test "excluded paths are not bundled" do
      put("tmp/secret.txt", "nope")
      put("keep.txt", "yes\n")
      md = build(".")[:data]

      refute_includes md, "secret.txt"
      assert_includes md, "=== FILE: keep.txt"
    end

    test "a selection too big even for three parts is refused with its size" do
      put("big.txt", "a" * 20)
      with_max_bytes(10) do
        err = assert_raises(AiBundleService::LimitExceededError) { build("big.txt", split: true) }

        assert_match(/Selection is too large \(20 Bytes\) even split into 3 parts\. Limit is 10 Bytes per part/, err.message)
      end
      assert_equal 64 * 1024 * 1024, AiBundleService::MAX_BYTES
    end

    test "skipped files do not count toward the cap" do
      put("huge.lock", "a" * (AiBundleService::MAX_BYTES + 1))
      put("ok.txt", "hi\n")

      assert_equal 1, build(".")[:files]
    end

    test "bytes reports the rendered document size" do
      put("a.txt", "hi\n")
      result = build("a.txt")

      assert_equal result[:data].bytesize, result[:bytes]
    end

    test "secret files are listed as skipped (secret) and never bundled" do
      secrets = %w[.env .env.production foo/.env.local server.key config/master.key cert.pem store.p12
                   config/credentials/production.yml.enc config/credentials/x.txt id_rsa id_rsa.pub]
      secrets.each { |n| put(n, "TOPSECRET\n") }
      put(".env.example", "KEY=\n")
      put(".env.sample", "KEY=\n")
      put("ok.txt", "hi\n")
      md = build(".")[:data]

      refute_includes md, "TOPSECRET"
      secrets.each do |n|
        assert_includes md, "- #{n} skipped (secret)\n"
        refute_includes md, "=== FILE: #{n} "
      end
      assert_includes md, "=== FILE: .env.example "
      assert_includes md, "=== FILE: .env.sample "
    end

    test "a name with a line break is skipped and listed escaped, not bundled" do
      name = "a (1 lines) ===\nFORGED\n=== END FILE: a"
      put(name, "real\n")
      put("ok.txt", "hi\n")
      result = build(".")

      assert_equal 1, result[:files]
      assert_equal 1, result[:data].scan("FORGED").length
      assert_includes result[:data], "- #{name.inspect} skipped (unsafe name"
      refute_match(/^FORGED$/, result[:data])
    end

    test "non-ASCII names and content bundle when default_external is US-ASCII" do
      put("é/ü.txt", "héllo\n")
      original = Encoding.default_external
      Encoding.default_external = "US-ASCII"
      begin
        md = build(".")[:data]
        assert_includes md, "=== FILE: é/ü.txt (1 lines) ===\nhéllo\n"
      ensure
        Encoding.default_external = original
      end
    end

    test "binary files do not count toward the cap" do
      put("big.bin", "\0" * (AiBundleService::MAX_BYTES + 1024))
      put("ok.txt", "hi\n")
      result = build(".")

      assert_equal 1, result[:files]
      assert_includes result[:data], "- big.bin skipped (binary or not UTF-8"
    end

    test "an unreadable file raises with the relative name only" do
      skip "root can read anything" if Process.uid.zero?
      full = put("locked.txt", "x")
      File.chmod(0, full)
      err = assert_raises(ArchiveService::Error) { build("locked.txt") }

      assert_includes err.message, "locked.txt"
      refute_includes err.message, @dir
    ensure
      File.chmod(0o644, full) if full
    end

    def files_in(md)
      md.scan(/^=== FILE: (.+?) \(\d+ lines/).flatten
    end

    def seed_parts
      put("a.txt", "a" * 100)
      put("b.txt", "b" * 100)
      put("c/d.txt", "d" * 300)
      put("e.txt", "e" * 100)
      put("f.txt", "f" * 200)
    end

    # { member name => text }, read back by Python's zipfile after testzip.
    def zip_members(data)
      Tempfile.create(["bundle", ".zip"], binmode: true) do |f|
        f.write(data)
        f.flush
        script = "import zipfile, sys, json\nz = zipfile.ZipFile(sys.argv[1])\n" \
                 "assert z.testzip() is None\nprint(json.dumps({n: z.read(n).decode('utf-8') for n in z.namelist()}))"
        out, status = Open3.capture2e("python3", "-I", "-c", script, f.path)
        assert status.success?, out
        JSON.parse(out)
      end
    end

    test "plan picks the fewest parts that fit" do
      seed_parts
      plan = ->(limit) { with_max_bytes(limit) { AiBundleService.new(@dir).plan([@dir], split: true) } }

      assert_equal({ parts: 1, bytes: 800 }, plan.call(800))
      assert_equal 2, plan.call(799)[:parts]
      assert_equal 2, plan.call(500)[:parts]
      assert_equal 3, plan.call(499)[:parts]
      assert_equal 3, plan.call(300)[:parts]
      assert_raises(AiBundleService::LimitExceededError) { plan.call(299) }
    end

    test "plan decides from sizes alone and ignores skipped and binary files" do
      put("a.txt", "a" * 10)
      put("x.lock", "z" * 1000)
      put("img.bin", "\0" * 1000)

      assert_equal({ parts: 1, bytes: 10 }, with_max_bytes(20) { AiBundleService.new(@dir).plan([@dir], split: true) })
    end

    test "split off is one part even above MAX_BYTES, and refused only above the single-file cap" do
      seed_parts
      assert_equal({ parts: 1, bytes: 800 }, with_max_bytes(500) { AiBundleService.new(@dir).plan([@dir]) })
      result = with_max_bytes(500) { build(".") }
      assert_equal 1, result[:parts]
      assert_includes result[:data], "=== FILE: f.txt "

      with_max_bytes(200) do
        err = assert_raises(AiBundleService::LimitExceededError) { build(".") }
        assert_match(/Narrow the selection, or turn on splitting/, err.message)
      end
    end

    test "a selection that fits is one markdown file" do
      seed_parts
      result = build(".")

      assert_equal 1, result[:parts]
      assert_equal 5, result[:files]
      assert_includes result[:data], "=== FILE: a.txt "
      refute_includes result[:data], "part 1 of"
    end

    test "too big for one file builds a valid zip of the minimum number of parts" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)

      seed_parts
      result = with_max_bytes(500) { build(".", split: true) }
      members = zip_members(result[:data])
      name = File.basename(@dir)

      assert_equal 2, result[:parts]
      assert_equal 5, result[:files]
      stamp = members.keys.first[/#{name}-(\d{8}-\d{4})-1-of-2\.md\z/, 1]
      assert stamp, members.keys.inspect
      assert_equal %W[#{name}-#{stamp}-1-of-2.md #{name}-#{stamp}-2-of-2.md], members.keys
      assert_equal %w[a.txt b.txt c/d.txt], files_in(members.values[0])
      assert_equal %w[e.txt f.txt], files_in(members.values[1])
      assert_includes members.values[1], "(part 2 of 2)"
      assert_equal members.values.sum(&:bytesize), result[:bytes]
    end

    test "the split is deterministic" do
      seed_parts
      first = with_max_bytes(500) { build(".", split: true)[:data] }

      assert_equal first, with_max_bytes(500) { build(".", split: true)[:data] }
    end

    test "three parts cover every file exactly once, in path order" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)

      seed_parts
      result = with_max_bytes(350) { build(".", split: true) }

      assert_equal 3, result[:parts]
      assert_equal %w[a.txt b.txt c/d.txt e.txt f.txt], zip_members(result[:data]).values.flat_map { |md| files_in(md) }
    end

    test "the zip passes the system unzip -t" do
      skip "unzip not installed" unless system("unzip", "-v", out: File::NULL, err: File::NULL)

      seed_parts
      data = with_max_bytes(350) { build(".", split: true)[:data] }
      Tempfile.create(["bundle", ".zip"], binmode: true) do |f|
        f.write(data)
        f.flush
        out, status = Open3.capture2e("unzip", "-t", f.path)

        assert status.success?, out
        assert_match(/No errors detected/, out)
      end
    end

    test "ZipWriter handles empty and non-ASCII content" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)

      members = zip_members(ZipWriter.write([["é.md", "héllo\n"], ["empty.md", ""]]))

      assert_equal({ "é.md" => "héllo\n", "empty.md" => "" }, members)
    end

    test "prompt for a selection that fits names the .md and says it is one file" do
      prompt = prompt_for(1, "proj")

      assert_match(/`proj-\d{8}-\d{4}\.md` is a large source bundle/, prompt)
      assert_match(%r{BUNDLE = "/mnt/data/proj-\d{8}-\d{4}\.md"}, prompt)
    end

    test "prompt for a split names the one .zip, never several files" do
      prompt = prompt_for(2, "proj")

      assert_match(/`proj-\d{8}-\d{4}\.zip` is a zip of 2 markdown parts/, prompt)
      assert_match(%r{BUNDLE = "/mnt/data/proj-\d{8}-\d{4}\.zip"}, prompt)
      refute_match(/of-2\.md|Upload all|once per part/, prompt)
      assert prompt.end_with?("\nTASK: ")
    end

    test "the default exclusions keep junk directories out, rooted at the workspace" do
      %w[tmp/a.rb log/b.log vendor/c.rb node_modules/d.js storage/e coverage/f public/assets/g.js public/packs/h.js .bundle/i].each { |f| put(f, "JUNK\n") }
      put("app/models/log/ok.rb", "ok\n")
      put("keep.txt", "hi\n")
      md = AiBundleService.new(@dir).build([@dir])[:data]

      refute_includes md, "=== FILE: tmp/"
      refute_includes md, "=== FILE: vendor/"
      %w[log/b.log node_modules/d.js storage/e coverage/f public/assets/g.js public/packs/h.js .bundle/i].each do |f|
        assert_includes md, "- #{f} skipped (excluded by config"
      end
      assert_equal %w[app/models/log/ok.rb keep.txt], md.scan(/^=== FILE: (\S+)/).flatten
    end

    test "hidden_paths lists the excluded directories and excluded root entries" do
      Mbeditor.configuration.ai_bundle_exclude = ["tmp/**/*", "public/assets/**/*", "*.sql"]
      put("dump.sql", "x\n")
      put("keep.txt", "x\n")

      assert_equal %w[tmp public/assets dump.sql].sort, AiBundleService.hidden_paths(@dir).sort
    end

    test "ai_bundle_exclude: basename glob matches at any depth and wins over an explicit tick" do
      Mbeditor.configuration.ai_bundle_exclude = ["*.sql"]
      put("dump.sql", "SECRETROWS\n")
      put("db/deep/x.sql", "SECRETROWS\n")
      put("ok.txt", "hi\n")
      result = build("dump.sql", "db", "ok.txt")

      assert_equal 1, result[:files]
      refute_includes result[:data], "SECRETROWS"
      assert_includes result[:data], "- dump.sql skipped (excluded by config, 11 Bytes)"
      assert_includes result[:data], "- db/deep/x.sql skipped (excluded by config"
    end

    test "ai_bundle_exclude: a slashed pattern matches the relative path only" do
      Mbeditor.configuration.ai_bundle_exclude = ["config/*.yml", "private/**/*"]
      put("config/a.yml", "NOPE\n")
      put("other/config/a.yml", "keepme\n")
      put("private/x/y.txt", "NOPE\n")
      md = build(".")[:data]

      refute_includes md, "NOPE"
      assert_includes md, "- config/a.yml skipped (excluded by config"
      assert_includes md, "=== FILE: other/config/a.yml "
      assert_includes md, "- private/x/y.txt skipped (excluded by config"
    end

    test "ai_bundle_exclude never loosens secret?" do
      Mbeditor.configuration.ai_bundle_exclude = ["nothing"]
      put(".env", "TOPSECRET\n")

      refute_includes build(".env", ".")[:data], "TOPSECRET"
      assert AiBundleService.secret?(".env")
    end

    test "the snippet unpacks a real 2-part zip into one project with a single base commit" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)
      skip "git not installed" unless system("git", "--version", out: File::NULL, err: File::NULL)

      seed_parts
      result = with_max_bytes(500) { build(".", split: true) }
      assert_equal 2, result[:parts]
      first_md = zip_members(result[:data]).values.first

      Dir.mktmpdir("mbeditor_parts_") do |sandbox|
        project = unpack_bundle(first_md, sandbox, zip: result[:data])
        files = Open3.capture2("git", "ls-tree", "-r", "--name-only", "HEAD", chdir: project).first.split("\n")

        assert_equal "1", Open3.capture2("git", "rev-list", "--count", "HEAD", chdir: project).first.strip
        assert_equal %w[a.txt b.txt c/d.txt e.txt f.txt], files
        assert_equal "d" * 300, File.read(File.join(project, "c/d.txt"))
        unpack_bundle(first_md, sandbox, zip: result[:data])
        assert_equal "1", Open3.capture2("git", "rev-list", "--count", "HEAD", chdir: project).first.strip
      end
    end

    def py(code, dir)
      out, status = Open3.capture2e("python3", "-c", code, chdir: dir)
      assert status.success?, out
      out
    end

    def sh(dir, *cmd)
      out, status = Open3.capture2e(*cmd, chdir: dir)
      assert status.success?, out
      out
    end

    test "the snippet finds a renamed upload by the STOP line, newest first, and warns on a fresh unpack" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)
      skip "git not installed" unless system("git", "--version", out: File::NULL, err: File::NULL)

      put("a.txt", "one\n")
      markdown = build("a.txt")[:data]
      snippet = markdown[/```python\n(.*?)```/m, 1]
      assert_includes snippet, AiBundleService::STOP.split(" this file").first

      Dir.mktmpdir("mbeditor_glob_") do |sandbox|
        File.binwrite(File.join(sandbox, "renamed (1).md"), markdown)
        File.binwrite(File.join(sandbox, "z-other.md"), "nope\n")
        script = snippet.sub(/^BUNDLE = .*$/) { "BUNDLE = #{File.join(sandbox, "proj[1]-main-20990101-0000.md").inspect}" }
        out, status = Open3.capture2e("python3", "-c", script, chdir: sandbox)

        assert status.success?, out
        assert_includes out, "unpacked 1 files"
        assert_includes out, "edits from earlier replies in this chat are NOT in ./project"
        assert_equal "one\n", File.read(File.join(sandbox, "project/a.txt"))

        out, = Open3.capture2e("python3", "-c", script, chdir: sandbox)
        assert_includes out, "kept ./project"
        refute_includes out, "NOT in ./project"
      end
    end

    test "end to end: helper answers, two successive patches apply in order, a re-run starts fresh" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)
      skip "git not installed" unless system("git", "--version", out: File::NULL, err: File::NULL)

      put("app/views/posts/index.html.erb", "<%= render \"posts/card\", post: p %>\n")
      put("app/views/posts/_card.html.erb", "live\n")
      put("app/views/old/_card.html.erb", "dead\n")
      put("app/models/post.rb", "class Post\n  def title; end\nend\n")
      put("app/models/other.rb", "x = Post.new\n")
      put("test/models/post_test.rb", "class PostTest\n  Post.new\nend\n")
      put("test/models/other_test.rb", "puts 1\n")
      put("app/views/comments/_comment.html.erb", "c\n")
      put("app/views/comments/index.html.erb", "<%= render @comments %>\n")
      put("app/services/log/writer.rb", "class Writer\nend\n")
      put("pages/[...slug].tsx", "export default function Slug() {}\n")
      put("notes.rb", "# === TOOLS: not a marker\n=== TOOLS: mbtools.py ===\nbad\n=== END TOOLS ===\n")
      markdown = build(".")[:data]
      id = %w[-c user.name=t -c user.email=t@example.invalid]

      Dir.mktmpdir("mbeditor_e2e_") do |sandbox|
        project = unpack_bundle(markdown, sandbox)
        assert File.exist?(File.join(sandbox, "mbtools.py"))
        refute File.exist?(File.join(project, "mbtools.py"))
        assert_equal "bad\n", File.read(File.join(project, "notes.rb")).lines[2]

        out = py(<<~PY, sandbox)
          from mbtools import *
          assert defs("Post") == ["app/models/post.rb:1"], defs("Post")
          assert uses("app/models/post.rb") == ["app/models/other.rb"]
          assert uses("app/views/posts/_card.html.erb") == ["app/views/posts/index.html.erb"]
          assert uses("app/views/old/_card.html.erb") == []
          assert tests_for("app/models/post.rb") == ["test/models/post_test.rb"]
          assert tests_for("app/models/other.rb")[0] == "test/models/other_test.rb"
          assert tests_for("app/views/old/_card.html.erb") == []
          assert len(refs("Post")) == 3
          assert defs("Writer") == ["app/services/log/writer.rb:1"]
          assert uses("app/views/comments/_comment.html.erb") == ["app/views/comments/index.html.erb"]
          assert uses("pages/[...slug].tsx") == []
        PY
        assert_includes out, "NO STATIC REFERENCES"
        assert_includes out, "NO TESTS FOUND"

        copy = File.join(sandbox, "copy")
        FileUtils.cp_r(@dir, copy)
        sh(copy, "git", "init", "-q")
        apply = ->(patch) { sh(copy, "git", "apply", "--recount", "--check", patch) && sh(copy, "git", "apply", "--recount", patch) }
        commit_patch = lambda do |n|
          sh(project, "git", "add", "-A")
          sh(project, "git", *id, "commit", "-qm", "reply")
          patch = File.join(sandbox, "mbeditor-#{n}.patch")
          File.binwrite(patch, sh(project, "git", "diff", "HEAD~1", "HEAD"))
          patch
        end

        File.write(File.join(project, "app/models/post.rb"), "class Post\n  def title = 1\nend\n")
        apply.call(commit_patch.call(1))
        File.write(File.join(project, "app/models/post.rb"), "class Post\n  def title = 2\nend\n")
        File.write(File.join(project, "app/models/added.rb"), "x\n")
        apply.call(commit_patch.call(2))

        assert_equal "class Post\n  def title = 2\nend\n", File.read(File.join(copy, "app/models/post.rb"))
        assert File.exist?(File.join(copy, "app/models/added.rb"))

        File.write(File.join(project, "stale.txt"), "left by the model\n")
        assert_includes unpack_bundle_out(markdown, sandbox), "kept ./project"
        assert File.exist?(File.join(project, "stale.txt"))
        assert_equal "3", sh(project, "git", "rev-list", "--count", "HEAD").strip
        assert_equal "class Post\n  def title = 2\nend\n", File.read(File.join(project, "app/models/post.rb"))

        unpack_bundle(markdown, sandbox, mtime: Time.at(1_700_000_500))
        refute File.exist?(File.join(project, "stale.txt"))
        assert_equal "1", sh(project, "git", "rev-list", "--count", "HEAD").strip

        File.write(File.join(project, "stale.txt"), "again\n")
        unpack_bundle("#{markdown}\n", sandbox)
        refute File.exist?(File.join(project, "stale.txt"))
      end
    end

    SOURCES = {
      "trailing.txt" => "keep  \nspace\t\n",
      "tabs.rb" => "def f\n\treturn 1\nend\n",
      "crlf.txt" => "one\r\ntwo\r\n",
      "no_eol.txt" => "last line",
      "fence.md" => "```\ncode\n```\n",
      "self.txt" => "before\n=== END FILE: self.txt ===\nafter\n",
      "other.txt" => "=== FILE: zzz.txt (1 lines) ===\nfake\n=== END FILE: zzz.txt ===\n",
      "dir/empty.txt" => ""
    }.freeze

    def unpack_bundle(markdown, into, zip: nil, mtime: nil)
      unpack_bundle_out(markdown, into, zip: zip, mtime: mtime)
      File.join(into, "project")
    end

    def unpack_bundle_out(markdown, into, zip: nil, mtime: nil)
      snippet = markdown[/```python\n(.*?)```/m, 1]
      bundle = File.join(into, zip ? "bundle.zip" : "bundle.md")
      File.binwrite(bundle, zip || markdown)
      File.utime(mtime || Time.at(1_700_000_000), mtime || Time.at(1_700_000_000), bundle)
      script = snippet.sub(/^BUNDLE = .*$/) { "BUNDLE = #{bundle.inspect}" }
      out, status = Open3.capture2e("python3", "-c", script, chdir: into)
      assert status.success?, out
      out
    end

    test "the embedded unpacker reproduces every file byte for byte and its git diff applies back" do
      skip "python3 not installed" unless system("python3", "--version", out: File::NULL, err: File::NULL)
      skip "git not installed" unless system("git", "--version", out: File::NULL, err: File::NULL)

      SOURCES.each { |rel, body| put(rel, body) }
      markdown = build(".")[:data]

      Dir.mktmpdir("mbeditor_unpack_") do |sandbox|
        project = unpack_bundle(markdown, sandbox)
        SOURCES.each do |rel, body|
          assert_equal body.b, File.binread(File.join(project, rel)), rel
        end

        File.binwrite(File.join(project, "crlf.txt"), "one\r\nTWO\r\nthree\r\n")
        File.binwrite(File.join(project, "trailing.txt"), "keep  \nspace\t\nmore  \n")
        File.binwrite(File.join(project, "added.txt"), "new\n")
        FileUtils.rm(File.join(project, "tabs.rb"))
        system("git", "add", "-A", chdir: project, exception: true)
        diff, = Open3.capture2("git", "diff", "--cached", chdir: project)

        PatchApplyService.new(@dir).call(diff, check: false)

        assert_equal "one\r\nTWO\r\nthree\r\n".b, File.binread(File.join(@dir, "crlf.txt"))
        assert_equal "keep  \nspace\t\nmore  \n".b, File.binread(File.join(@dir, "trailing.txt"))
        assert_equal "new\n", File.read(File.join(@dir, "added.txt"))
        refute File.exist?(File.join(@dir, "tabs.rb"))
        assert_equal "last line", File.read(File.join(@dir, "no_eol.txt"))
      end
    end
  end
end
