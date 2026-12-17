# frozen_string_literal: true

require "system_test_helper"

module Mbeditor
  class AiPanelSystemTest < ActionDispatch::SystemTestCase
    driven_by :cuprite, options: MBEDITOR_CUPRITE_OPTIONS.dup

    PATCH = "diff --git a/a.rb b/a.rb\n--- a/a.rb\n+++ b/a.rb\n@@ -1 +1 @@\n-class A; end\n+class A2; end\n"

    def setup
      @workspace = Dir.mktmpdir("mbeditor_ai_panel_")
      File.write(File.join(@workspace, "a.rb"), "class A; end\n")
      File.write(File.join(@workspace, "b.rb"), "class B; end\n")
      @patch_file = File.join(Dir.mktmpdir("mbeditor_ai_patch_"), "fix.patch")
      File.write(@patch_file, PATCH)
      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root       = @workspace
        c.excluded_paths       = %w[.git tmp log]
        c.authenticate_with    = nil
      end
    end

    def teardown
      Capybara.reset_sessions!
      FileUtils.rm_rf(@workspace)
      FileUtils.rm_rf(File.dirname(@patch_file))
    end

    def open_panel
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".statusbar-btn[title^='AI panel']").click
      assert_selector ".ai-panel"
    end

    test "a sent task becomes a round with a copyable message, and survives a reload" do
      open_panel
      composer = find(".ai-composer textarea")
      composer.send_keys("Rename A", :enter)

      assert_selector ".ai-bubble-user", text: "Rename A"
      assert_selector ".ai-message", text: "TASK: Rename A"
      assert_selector ".ai-bubble-reply button[aria-label='Copy message']"
      assert_selector ".ai-bundle button", text: "Download"
      assert_equal "", composer.value

      sleep 1 # the thread save is debounced
      open_panel
      assert_selector ".ai-message", text: "TASK: Rename A", wait: 10
    end

    test "New thread archives the thread under the branch and Thread history brings it back" do
      system("git", "-C", @workspace, "init", "-q", "-b", "main", exception: true)
      system("git", "-C", @workspace, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init", exception: true)
      open_panel
      find(".ai-composer textarea").send_keys("Rename A", :enter)
      assert_selector ".ai-message", text: "TASK: Rename A"

      find("button[aria-label='New thread']").click
      assert_no_selector ".ai-bubble-user"

      find("button[aria-label='Thread history']").click
      find(".ai-history-row", text: "Rename A").click
      assert_selector ".ai-message", text: "TASK: Rename A"
    end

    test "@ picks a workspace file as a reference that goes into the message" do
      open_panel
      composer = find(".ai-composer textarea")
      composer.send_keys("Fix @b.r")
      assert_selector ".ai-mention-item", text: "b.rb"
      composer.send_keys(:enter)

      assert_selector ".ai-composer .ai-ref", text: "b.rb"
      assert_equal "Fix b.rb ", composer.value
      composer.send_keys("it", :enter)
      assert_selector ".ai-message", text: "References:\n- b.rb"
    end

    test "the editor action adds the selected lines and opens the panel" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "a.rb", minimum: 1).first.double_click
      assert_selector ".monaco-editor", wait: 10
      page.execute_script(<<~JS)
        var ed = window.__mbeditorModels['a.rb'].editor;
        ed.setSelection(new monaco.Selection(1, 1, 1, 5));
        ed.getAction('mbeditor.addToAiMessage').run();
      JS

      assert_selector ".ai-panel .ai-composer .ai-ref", text: "a.rb:1"
    end

    test "a patch added under a round is checked, then applied" do
      open_panel
      find(".ai-composer textarea").send_keys("Rename A", :enter)
      assert_selector ".ai-bubble-user"
      find(".ai-composer-actions input[type=file]", visible: :all).attach_file(@patch_file, make_visible: true)

      assert_selector ".ai-patch", text: "fix.patch"
      assert_selector ".ai-patch .ai-card-status", text: "applies cleanly", wait: 10
      find(".ai-patch button", text: "Apply").click

      assert_selector ".ai-patch .ai-card-status", text: "applied", wait: 10
      assert_equal "class A2; end\n", File.read(File.join(@workspace, "a.rb"))
    end

    test "Diff opens one review tab for the whole patch; unticking a hunk changes what Apply writes; search narrows to a file" do
      lines = (1..20).map { |i| "l#{i}\n" }
      File.write(File.join(@workspace, "a.rb"), lines.join)
      File.write(@patch_file, <<~PATCH)
        diff --git a/a.rb b/a.rb
        --- a/a.rb
        +++ b/a.rb
        @@ -1,3 +1,3 @@
         l1
        -l2
        +L2
         l3
        @@ -17,3 +17,3 @@
         l17
        -l18
        +L18
         l19
        diff --git a/b.rb b/b.rb
        --- a/b.rb
        +++ b/b.rb
        @@ -1 +1 @@
        -class B; end
        +class BB; end
      PATCH
      open_panel
      find(".ai-composer textarea").send_keys("Edit", :enter)
      assert_selector ".ai-bubble-user"
      find(".ai-composer-actions input[type=file]", visible: :all).attach_file(@patch_file, make_visible: true)
      assert_selector ".ai-patch .ai-card-status", text: "applies cleanly", wait: 10
      assert_no_button "Choose hunks"
      find(".ai-patch button", text: "Diff", exact_text: true).click

      assert_selector ".prv .prv-file", count: 2, wait: 10
      assert_selector ".prv-file-bar", text: "a.rb"
      assert_selector ".prv-file-bar", text: "b.rb"
      assert_text "3 of 3 selected"
      assert_equal "l2\n", File.readlines(File.join(@workspace, "a.rb"))[1]

      all(".prv-hunk-head input")[1].click
      assert_text "2 of 3 selected"

      find(".prv-search").set("BB")
      assert_selector ".prv .prv-file", count: 1
      assert_selector "mark.prv-hit", text: "BB"
      assert_text "1 match in 1 file"
      find(".prv-search").set("")
      assert_selector ".prv .prv-file", count: 2

      find(".prv button", text: "Apply selected").click
      assert_selector ".ai-patch .ai-card-status", text: "applied", wait: 10
      written = File.readlines(File.join(@workspace, "a.rb"))
      assert_equal "L2\n", written[1]
      assert_equal "l18\n", written[17]
      assert_equal "class BB; end\n", File.read(File.join(@workspace, "b.rb"))
      assert_no_selector ".prv", wait: 10
    end

    test "the git and AI panels close each other" do
      system("git", "-C", @workspace, "init", "-q", "-b", "main", exception: true)
      system("git", "-C", @workspace, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init", exception: true)
      open_panel
      find("button[title*='the git panel']").click
      assert_no_selector ".ai-panel"
      find(".statusbar-btn[title^='AI panel']").click
      assert_selector ".ai-panel"
      assert_selector "button[title^='Show the git panel']"
    end

    test "the ticked export files survive a reload" do
      open_panel
      find(".ai-panel-header button[title='Files in the bundle']").click
      assert_selector ".ai-export"
      all(".ai-export label", text: "b.rb").first.find("input[type=checkbox]").click
      assert_selector ".ai-export label:has(input:checked)", text: "b.rb"

      sleep 1
      open_panel
      find(".ai-panel-header button[title='Files in the bundle']").click
      assert_selector ".ai-export label:has(input:checked)", text: "b.rb", wait: 10
    end

    test "pasting patch text into the composer queues it and leaves the message alone" do
      open_panel
      find(".ai-composer textarea").send_keys("Edit", :enter)
      assert_selector ".ai-bubble-user"
      find(".ai-composer textarea").set("keep me")
      page.execute_script(<<~JS, PATCH)
        var ta = document.querySelector('.ai-composer textarea');
        var dt = new DataTransfer();
        dt.setData('text/plain', arguments[0]);
        ta.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      JS
      assert_selector ".ai-patch", text: "Pasted 1", wait: 10
      assert_equal "keep me", find(".ai-composer textarea").value

      page.execute_script(<<~JS, PATCH)
        var dt = new DataTransfer();
        dt.setData('text/plain', arguments[0]);
        document.querySelector('.ai-panel-header').dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      JS
      assert_selector ".ai-patch", text: "Pasted 2", wait: 10
    end
  end
end
