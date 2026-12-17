# frozen_string_literal: true

require "system_test_helper"

module Mbeditor
  class EditorSystemTest < ActionDispatch::SystemTestCase
    driven_by :cuprite, options: MBEDITOR_CUPRITE_OPTIONS.dup

    def setup
      # The collaboration doc store is a process-level singleton shared with the
      # in-process Capybara server; clear it so buffered CRDT state from a prior
      # test can't leak into a late-join here.
      Mbeditor::CollaborationDocStore.reset! if defined?(Mbeditor::CollaborationDocStore)
      # Same story for the presence registry: a participant left over from a prior
      # test would make collaboration activate before this test's peer joins.
      Mbeditor::PresenceRegistry.reset! if defined?(Mbeditor::PresenceRegistry)
      @workspace = Dir.mktmpdir("mbeditor_sys_")
      FileUtils.mkdir_p(File.join(@workspace, "app", "models"))
      File.write(File.join(@workspace, "README.md"), "# Hello\n")
      File.write(File.join(@workspace, "Gemfile"), "source \"https://rubygems.org\"\n")
      File.write(File.join(@workspace, "Gemfile.lock"), "GEM\n  specs:\n")
      File.write(File.join(@workspace, "app", "models", "user.rb"), "class User; end\n")
      # Go-to-definition fixtures. `sharedHelperXyz` is defined at top level in
      # BOTH files — ordinary under Sprockets — and the other file sorts first
      # in the server's scan order, so "first result wins" would leave the file
      # you are in. `onlyOverThereXyz` exists only in the other file.
      File.write(File.join(@workspace, "aaa_goto_other.js"), <<~JS)
        function sharedHelperXyz(a) {
          return 'other file: ' + a;
        }
        function onlyOverThereXyz() {
          return 'only over there';
        }
      JS
      File.write(File.join(@workspace, "goto_here.js"), <<~JS)
        function sharedHelperXyz(a) {
          return 'this file: ' + a;
        }
        function callsLocal() {
          return sharedHelperXyz(1);
        }
        function callsRemote() {
          return onlyOverThereXyz();
        }
      JS
      # Route-hint fixture. The dummy app routes `resources :orders`, so these
      # actions resolve against a real route set.
      FileUtils.mkdir_p(File.join(@workspace, "app", "controllers"))
      File.write(File.join(@workspace, "app", "controllers", "orders_controller.rb"), <<~RUBY)
        class OrdersController < ApplicationController
          def index
            render plain: "orders"
          end
        end
      RUBY
      File.write(File.join(@workspace, "nested_example.rb"), "class Demo\n    def call\nend")
      # Hover-guard fixture: a `#` comment with a word inside it, and a short
      # def line with decoration space after it.
      File.write(File.join(@workspace, "widget.rb"), <<~RUBY)
        class Widget
          # prepare_data builds the payload
          def build
            prepare_data
          end

          def prepare_data
            {}
          end
        end
      RUBY
      # Task 2 tokenizer fixture. Keep it outside Task 3's test/ and spec/
      # outline fixtures so each task owns its own setup data.
      File.write(File.join(@workspace, "tokenization_test.rb"), "class TokenizationTest; end\n")
      FileUtils.mkdir_p(File.join(@workspace, "test", "models"))
      FileUtils.mkdir_p(File.join(@workspace, "spec", "models"))
      File.write(File.join(@workspace, "test", "models", "user_test.rb"), <<~RUBY)
        class UserTest
          private
          def helper
          end

          test "is valid" do
          end
        end
      RUBY
      File.write(File.join(@workspace, "spec", "models", "user_spec.rb"), <<~RUBY)
        RSpec.describe User do
          context "when active" do
            it "is valid" do
            end
          end
        end
      RUBY
      File.write(File.join(@workspace, "component.jsx"), "<div")
      File.write(File.join(@workspace, "view_example.html.erb"), "<div")
      File.write(File.join(@workspace, "page_example.html"), "<div")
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
      Mbeditor.configure { |c| c.authenticate_with = nil }
    end

    # Collaboration activates only once another participant is connected, never on
    # cable availability alone — on your own the editor keeps persistent undo and
    # external-change detection. So any test that needs a live room has to put a
    # second participant on the cable first. This opens one and leaves it
    # connected; Capybara tears the session down in teardown.
    def join_collaboration_peer(session_name = :collab_peer)
      Capybara.using_session(session_name) do
        visit "/mbeditor"
        assert_selector ".file-tree", wait: 10
        page.execute_script("window.WebSocketService.connect(true);")
        assert wait_for_js("window.WebSocketService.isCableAvailable()"),
               "the peer session should reach Action Cable"
      end
    end

    def expand_tree_folder(path)
      find(".tree-item[data-path='#{path}']").click
    end

    test "page loads and React mounts" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
    end

    test "file tree shows workspace files" do
      visit "/mbeditor"
      assert_text "README.md", wait: 10
    end

    test "collaborative-editing globals are reachable from the browser" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # The vendored collab bundle publishes the exact contract the frontend
      # collaboration slices bind against (matching the upstream npm names).
      assert_equal "object", wait_for_global_typeof("window.Y"),
                   "Yjs (window.Y) should be exposed by the vendored collab bundle"
      assert_equal "function", wait_for_global_typeof("window.MonacoBinding"),
                   "y-monaco (window.MonacoBinding) should be exposed by the vendored collab bundle"
      assert_equal "object", wait_for_global_typeof("window.awarenessProtocol"),
                   "y-protocols awareness (window.awarenessProtocol) should be exposed by the vendored collab bundle"

      # Spot-check the members the later slices actually use, so a bad rebuild
      # (e.g. tree-shaken exports) fails loudly rather than at runtime.
      assert_equal "function", page.evaluate_script("typeof window.Y.Doc")
      assert_equal "function", page.evaluate_script("typeof window.Y.UndoManager")
      assert_equal "function", page.evaluate_script("typeof window.Y.applyUpdate")
      assert_equal "function", page.evaluate_script("typeof window.awarenessProtocol.Awareness")
      assert_equal "function", page.evaluate_script("typeof window.awarenessProtocol.encodeAwarenessUpdate")
    end

    def open_collab_bound_readme
      # A room needs someone to be in it — see join_collaboration_peer.
      join_collaboration_peer

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # Cable is mounted in the dummy app; establish the WebSocket up front so the
      # first opener seeds and binds the shared Yjs document deterministically (the
      # app's own auto-connect is timing-sensitive under headless Chrome).
      page.execute_script("window.WebSocketService.connect(true);")
      assert wait_for_js("window.WebSocketService.isCableAvailable()"),
             "Action Cable should be available in the dummy app"

      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10
      assert wait_for_js("window.CollaborationService.isAttached('README.md')"),
             "collaboration binding should attach for README.md"
      wait_for_editor_value("# Hello\n")
    end

    # Skipping collab-bound tabs used to leave the shared buffer on the old text,
    # and the next save wrote it back over the external change. A clean buffer
    # now takes the disk content, exactly once.
    test "external on-disk edit replaces a clean collaboratively-bound buffer once" do
      open_collab_bound_readme

      File.write(File.join(@workspace, "README.md"), "# Changed on disk\n")
      # SidebarActionButton keeps its tooltip on a data-tip wrapper, not a title attribute.
      find("button[aria-label='Refresh workspace']").click

      wait_for_editor_value("# Changed on disk\n", timeout: 10)
      assert_editor_value_stays("# Changed on disk\n")
    end

    test "external on-disk edit does not clobber unsaved shared edits" do
      open_collab_bound_readme
      page.execute_script(<<~'JS')
        var ed = window.__mbeditorActiveEditor;
        ed.executeEdits('test', [{ range: new monaco.Range(2, 1, 2, 1), text: 'unsaved\n' }]);
      JS
      wait_for_editor_value("# Hello\nunsaved\n")

      File.write(File.join(@workspace, "README.md"), "# Changed on disk\n")
      find("button[aria-label='Refresh workspace']").click

      assert_selector "button", text: "Discard & Reload", wait: 10
      assert_editor_value_stays("# Hello\nunsaved\n")
    end

    test "an already-open tab joins the room once a participant arrives" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # Open a file with the cable held down, so its editor is built in single-user
      # mode. This is the first-paint race: a restored tab can mount before the
      # cable connects. (Stubbing the predicate is deterministic; the app's own
      # async auto-connect would otherwise re-enable cable mid-test.)
      page.execute_script(<<~'JS')
        window.__origCableAvailable = window.WebSocketService.isCableAvailable;
        window.WebSocketService.isCableAvailable = function () { return false; };
      JS
      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10
      refute wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 2),
             "precondition: the file should open without collaboration while cable is down"

      # Cable alone must NOT be enough — that was the old behaviour, and it put
      # every solo user into collaboration mode with nobody on the other end.
      page.execute_script(<<~'JS')
        window.WebSocketService.isCableAvailable = window.__origCableAvailable;
        window.WebSocketService.connect(true);
      JS
      assert wait_for_js("window.WebSocketService.isCableAvailable()")
      refute wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 3),
             "cable being up on its own must not activate collaboration"

      # A second participant arrives. The already-open tab joins the room on its
      # own — no close/reopen needed.
      join_collaboration_peer

      assert wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 15),
             "an already-open tab should join collaboration once a participant arrives"
    end

    test "a participant's colour survives a reload" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      before = page.evaluate_script("window.CollaborationIdentity.get().color")
      client_before = page.evaluate_script("window.CollaborationIdentity.get().clientId")

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      after = page.evaluate_script("window.CollaborationIdentity.get().color")
      client_after = page.evaluate_script("window.CollaborationIdentity.get().clientId")

      # Seeding the colour on the per-load client id made every refresh hand you a
      # new colour, which peers saw as your caret changing hue for no reason.
      assert_equal before, after, "colour should be stable across a reload"
      refute_equal client_before, client_after,
                   "precondition: the client id is per-connection and should differ"
    end

    test "a late joiner receives the first browser's existing edits" do
      # B connects first but stays out of the file. It is A's *participant*, which
      # is what lets A's room activate at all; B is the late joiner to the file.
      Capybara.using_session(:browser_b) do
        visit "/mbeditor"
        assert_selector ".file-tree", wait: 10
        page.execute_script("window.WebSocketService.connect(true);")
        assert wait_for_js("window.WebSocketService.isCableAvailable()")
      end

      Capybara.using_session(:browser_a) do
        visit "/mbeditor"
        assert_selector ".file-tree", wait: 10
        page.execute_script("window.WebSocketService.connect(true);")
        assert wait_for_js("window.WebSocketService.isCableAvailable()")
        all(".tree-item-name", text: "README.md").first.click
        assert_selector ".monaco-editor", wait: 10
        assert wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 15),
               "browser A should bind the room"

        # An edit that flows through the binding into the shared Yjs document.
        page.execute_script(<<~'JS')
          var ed = window.__mbeditorActiveEditor;
          ed.setPosition({ lineNumber: 1, column: 1 });
          ed.focus();
          ed.trigger('keyboard', 'type', { text: 'COLLAB-EDIT ' });
        JS
        wait_for_editor_value("COLLAB-EDIT # Hello\n")
      end

      Capybara.using_session(:browser_b) do
        all(".tree-item-name", text: "README.md").first.click
        assert_selector ".monaco-editor", wait: 10
        assert wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 15),
               "browser B should bind the room"

        # B joined after A's edit; the late-join sync must carry A's existing edits.
        assert wait_for_js(
          "window.__mbeditorActiveEditor && window.__mbeditorActiveEditor.getValue().indexOf('COLLAB-EDIT') !== -1",
          timeout: 15
        ), "late joiner should receive the first browser's existing edits"
      end

      # And a subsequent edit in A propagates live to the already-open B.
      Capybara.using_session(:browser_a) do
        page.execute_script(<<~'JS')
          var ed = window.__mbeditorActiveEditor;
          ed.setPosition({ lineNumber: 1, column: 1 });
          ed.focus();
          ed.trigger('keyboard', 'type', { text: 'LIVE-EDIT ' });
        JS
      end
      Capybara.using_session(:browser_b) do
        assert wait_for_js(
          "window.__mbeditorActiveEditor && window.__mbeditorActiveEditor.getValue().indexOf('LIVE-EDIT') !== -1",
          timeout: 15
        ), "a live edit in the first browser should propagate to the second"
      end
    end

    test "edits made before collaboration activates reach a later second browser" do
      Capybara.using_session(:browser_a) do
        visit "/mbeditor"
        assert_selector ".file-tree", wait: 10
        # Open + edit while collaboration is unavailable (single-user), mirroring a
        # tab that was already open with edits before the cable connected.
        page.execute_script(<<~'JS')
          window.__origCableAvailable = window.WebSocketService.isCableAvailable;
          window.WebSocketService.isCableAvailable = function () { return false; };
        JS
        all(".tree-item-name", text: "README.md").first.click
        assert_selector ".monaco-editor", wait: 10
        page.execute_script(<<~'JS')
          var ed = window.__mbeditorActiveEditor;
          ed.setPosition({ lineNumber: 1, column: 1 });
          ed.focus();
          ed.trigger('keyboard', 'type', { text: 'PRECONNECT-EDIT ' });
        JS
        wait_for_editor_value("PRECONNECT-EDIT # Hello\n")
      end

      # A participant arrives, which is what makes collaboration available at all.
      join_collaboration_peer

      Capybara.using_session(:browser_a) do
        # Now collaboration becomes available; A should join and seed its edits.
        page.execute_script(<<~'JS')
          window.WebSocketService.isCableAvailable = window.__origCableAvailable;
          window.WebSocketService.connect(true);
        JS
        assert wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 15),
               "browser A should join the room once a participant is present"
      end

      Capybara.using_session(:browser_b) do
        visit "/mbeditor"
        assert_selector ".file-tree", wait: 10
        # B also opens single-user first, then its cable connects — so B joins the
        # room by rebuilding as a late-joiner (the real auto-connect ordering).
        page.execute_script(<<~'JS')
          window.__origCableAvailable = window.WebSocketService.isCableAvailable;
          window.WebSocketService.isCableAvailable = function () { return false; };
        JS
        all(".tree-item-name", text: "README.md").first.click
        assert_selector ".monaco-editor", wait: 10
        page.execute_script(<<~'JS')
          window.WebSocketService.isCableAvailable = window.__origCableAvailable;
          window.WebSocketService.connect(true);
        JS
        unless wait_for_js("window.CollaborationService.isAttached('README.md')", timeout: 15)
          diag = page.evaluate_script(<<~'JS')
            JSON.stringify({
              cable: window.WebSocketService.isCableAvailable(),
              connected: window.WebSocketService.isConnected(),
              available: window.CollaborationService.isAvailable(),
              bound: window.CollaborationService.isBound('README.md'),
              models: Object.keys(window.__mbeditorModels || {})
            })
          JS
          flunk "browser B should bind the room after cable connects; state: #{diag}"
        end

        assert wait_for_js(
          "window.__mbeditorActiveEditor && window.__mbeditorActiveEditor.getValue().indexOf('PRECONNECT-EDIT') !== -1",
          timeout: 15
        ), "second browser should receive edits made before A joined collaboration"
      end
    end

    test "clicking a file opens it in the editor" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10
    end

    test "Gemfile and Gemfile.lock use ruby syntax" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      all(".tree-item-name", text: "Gemfile").first.click
      assert_selector ".monaco-editor", wait: 10
      assert_equal "ruby", active_editor_language

      all(".tree-item-name", text: "Gemfile.lock").first.click
      assert_selector ".monaco-editor", wait: 10
      assert_equal "ruby", active_editor_language
    end

    test "ruby test DSL receives structural Monaco tokens" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "tokenization_test.rb").first.click
      assert_selector ".monaco-editor", wait: 10

      result = page.evaluate_script(<<~'JS')
        (function () {
          var source = 'test "works" do\nRSpec.describe User do\nit "passes" do\nbefore do\nlet(:user) { User.new }\ntest? "ordinary predicate"\ndescribe= ordinary_value';
          var tokenLines = window.monaco.editor.tokenize(source, 'ruby');
          var tokens = [];

          for (var lineIndex = 0; lineIndex < tokenLines.length; lineIndex++) {
            var line = source.split("\n")[lineIndex];
            var lineTokens = tokenLines[lineIndex];
            for (var tokenIndex = 0; tokenIndex < lineTokens.length; tokenIndex++) {
              var token = lineTokens[tokenIndex];
              var nextToken = lineTokens[tokenIndex + 1];
              tokens.push({
                text: line.slice(token.offset, nextToken ? nextToken.offset : line.length),
                type: token.type
              });
            }
          }

          return {
            language: window.__mbeditorActiveEditor.getModel().getLanguageId(),
            tokens: tokens
          };
        })()
      JS

      assert_equal "ruby", result["language"]
      %w[test describe it before let].each do |word|
        token = result["tokens"].find { |candidate| candidate["text"] == word }
        assert token, "Expected a Monaco token for #{word.inspect}"
        refute_includes ["", "identifier.ruby"], token["type"],
                        "Expected #{word.inspect} to receive a structural Ruby token"
      end

      predicate = result["tokens"].find { |candidate| candidate["text"] == "test?" }
      assert predicate, "Expected a Monaco token for the ordinary predicate"
      assert_equal "identifier.ruby", predicate["type"]

      writer = result["tokens"].reverse.find { |candidate| candidate["text"] == "describe" }
      assert writer, "Expected a Monaco token for the ordinary writer"
      assert_equal "identifier.ruby", writer["type"]

      local_identifier = result["tokens"].find { |candidate| candidate["text"] == "ordinary_value" }
      assert local_identifier, "Expected a Monaco token for the ordinary identifier"
      assert_equal "identifier.ruby", local_identifier["type"]
    end

    test "test-aware Outline panel navigates to selected entries" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      find(".tree-item-name", text: "nested_example.rb").click
      assert_selector ".monaco-editor", wait: 10
      assert_selector "button[title='Jump to Method']"

      expand_tree_folder("test")
      expand_tree_folder("test/models")
      find(".tree-item-name", text: "user_test.rb").click
      assert_selector ".monaco-editor", wait: 10
      assert_selector "button[title='Jump to Outline']"
      find("button[title='Jump to Outline']").click
      assert_selector ".ide-methods-dropdown-visibility", text: "PRIVATE"
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='method']", text: "helper"
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='test'][data-outline-depth='0']", text: "is valid"

      # The component contract verifies these are native buttons. Cuprite's
      # send_keys does not synthesize their browser-default click, so exercise
      # the navigation handler directly here.
      find("button.ide-methods-dropdown-item[data-outline-kind='method']", text: "helper").click
      wait_for_editor_position({ "lineNumber" => 3, "column" => 1 })

      find("button[title='Jump to Outline']").click
      find("button.ide-methods-dropdown-item[data-outline-kind='test']", text: "is valid").click
      wait_for_editor_position({ "lineNumber" => 6, "column" => 1 })

      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue([
          'class UserTest',
          '  private',
          '  def helper',
          '  end',
          '',
          '  test "is valid" do',
          '  end',
          '',
          '  test "new case" do',
          '  end',
          'end'
        ].join("\n"));
      JS
      find("button[title='Jump to Outline']").click
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='test']", text: "new case"

      expand_tree_folder("spec")
      expand_tree_folder("spec/models")
      find(".tree-item-name", text: "user_spec.rb").click
      assert_selector ".monaco-editor", wait: 10
      find("button[title='Jump to Outline']").click
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='suite'][data-outline-depth='0']", text: "User"
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='suite'][data-outline-depth='1']", text: "when active"
      assert_selector ".ide-methods-dropdown-item[data-outline-kind='test'][data-outline-depth='2']", text: "is valid"
    end

    test "Ctrl+P opens the quick-open dialog" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find("body").send_keys([:control, "p"])
      assert_selector "dialog.mb-dialog[open] .quick-open-box", wait: 5

      find(".quick-open-input").set("README")
      assert_selector ".quick-open-result-icon", wait: 5
      assert_selector ".quick-open-clear-btn", wait: 5

      find(".quick-open-clear-btn").click
      assert_equal "", find(".quick-open-input").value
    end

    # Closing the dialog hands focus back to the editor that had it, then the
    # tab switch unmounts that editor (EditorPanel is keyed by tab id), which
    # used to leave focus on <body>: the file opened but typing went nowhere.
    test "the file tree works from the keyboard" do
      visit "/mbeditor"
      assert_selector ".file-tree[role='tree'] .tree-item[role='treeitem'][data-path='app']", wait: 10
      page.execute_script("document.querySelector('[role=tree]').focus()")

      press = ->(*keys) { page.driver.browser.keyboard.type(*keys) }
      # The keyboard's row is the one aria-activedescendant names.
      cursor = lambda do
        page.evaluate_script(<<~JS)
          (function () {
            var tree = document.querySelector('[role=tree]');
            var id = tree.getAttribute('aria-activedescendant');
            var row = id && document.getElementById(id);
            return row ? row.getAttribute('data-path') : null;
          })()
        JS
      end
      expect_cursor = lambda do |path|
        assert wait_for_condition("tree cursor on #{path}", timeout: 5) { cursor.call == path || nil },
               "tree cursor is on #{cursor.call.inspect}, expected #{path.inspect}"
      end
      expanded = ->(path) { find(".tree-item[data-path='#{path}']")["aria-expanded"] }

      press.call(:down)
      expect_cursor.call("app")
      assert_equal "false", expanded.call("app")

      press.call(:right) # opens
      assert_selector ".tree-item[data-path='app'][aria-expanded='true']", wait: 5
      press.call(:right) # steps in
      expect_cursor.call("app/controllers")
      press.call(:down)
      expect_cursor.call("app/models")
      press.call(:right)
      assert_selector ".tree-item[data-path='app/models/user.rb']", wait: 5
      press.call(:right)
      expect_cursor.call("app/models/user.rb")
      assert_equal "3", find(".tree-item[data-path='app/models/user.rb']")["aria-level"]

      press.call(:left)  # a file steps out to its folder
      expect_cursor.call("app/models")
      press.call(:left)  # an open folder closes
      assert_selector ".tree-item[data-path='app/models'][aria-expanded='false']", wait: 5
      press.call(:left)  # a closed one steps out
      expect_cursor.call("app")
      press.call(:left)
      assert_selector ".tree-item[data-path='app'][aria-expanded='false']", wait: 5

      press.call(:end)
      last = page.evaluate_script("Array.from(document.querySelectorAll('.tree-item[data-path]')).pop().getAttribute('data-path')")
      expect_cursor.call(last)
      press.call(:home)
      expect_cursor.call("app")

      # Space previews the file and leaves focus in the tree.
      20.times do
        break if cursor.call == "Gemfile"
        press.call(:down)
        sleep 0.05
      end
      expect_cursor.call("Gemfile")
      press.call(:space)
      assert_selector ".tab-item.tab-soft", text: "Gemfile", wait: 10
      assert wait_for_condition("focus back on the tree", timeout: 5) {
        page.evaluate_script("document.activeElement.getAttribute('role') === 'tree'") || nil
      }

      # Enter opens it for real and puts focus in its editor.
      press.call(:enter)
      assert_selector ".tab-item:not(.tab-soft)", text: "Gemfile", wait: 10
      assert wait_for_condition("focus in the Gemfile editor", timeout: 10) {
        page.evaluate_script("!!(document.activeElement && document.activeElement.closest('.monaco-editor'))") || nil
      }
    end

    test "a file opened from quick open gets keyboard focus" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # Meta+P through the page keyboard, so focus stays where it is (a node's
      # send_keys clicks it first). Headless Chrome reports a Mac here, and on
      # a Mac Monaco takes Ctrl+P for cursor-up, so Cmd+P is the real gesture.
      quick_open = lambda do |name|
        page.driver.browser.keyboard.type([:Meta, "p"])
        input = find("dialog.mb-dialog[open] .quick-open-input", wait: 5)
        input.set(name)
        assert_selector ".quick-open-result-icon", wait: 5
        input.send_keys(:enter)
        assert_selector ".tab-item.active", text: name, wait: 10
        assert wait_for_condition("focus in the #{name} editor") {
          page.evaluate_script("!!(document.activeElement && document.activeElement.closest('.monaco-editor'))") || nil
        }, "focus is on #{page.evaluate_script('document.activeElement.tagName')}, not the editor"
      end

      quick_open.call("Gemfile")      # from nothing focused
      quick_open.call("Gemfile.lock") # from another editor: the case that broke
    end

    test "sidebar search shows loading and clear controls" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      find(".ide-activity-btn[title='Search']").click

      page.execute_script(<<~'JS')
        window.SearchService.projectSearch = function () {
          return new Promise(function () {});
        };
      JS

      find(".search-input").set("README")
      assert_selector ".search-loading-overlay", wait: 5
      assert_selector ".search-adornment-clear", wait: 5

      find(".search-adornment-clear").click
      assert_equal "", find(".search-input").value
      assert_no_selector ".search-loading-overlay", wait: 5
    end

    # The result list is windowed because a project-wide query can return up to
    # SearchReplaceService::MAX_RESULTS rows at five elements each. Rendering
    # them all built enough DOM to kill the tab, so the invariant worth pinning
    # is that the node count stays bounded while the scroll extent still
    # describes the whole list — that is what keeps the scrollbar honest and
    # keeps every row reachable.
    test "search results render a bounded window over the full result set" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".ide-activity-btn[title='Search']").click

      # Feed the store directly: this is about rendering 2_000 rows, not about
      # making the workspace contain 2_000 matches.
      page.execute_script(<<~'JS')
        var rows = [];
        for (var i = 0; i < 2000; i++) {
          rows.push({ file: 'app/models/thing_' + (i % 50) + '.rb', line: i + 1, col: 1, end_col: 5, text: 'row ' + i });
        }
        window.EditorStore.setState({ searchResults: rows });
      JS

      assert_selector ".search-result-item", wait: 5
      rendered = page.evaluate_script("document.querySelectorAll('.search-result-item').length")
      assert_operator rendered, :<, 100,
                      "expected a windowed list, got #{rendered} rows in the DOM"

      # 2_000 rows at the fixed 40px row height, so the scrollbar spans the
      # whole set even though almost none of it exists as DOM.
      scroll_height = page.evaluate_script("document.querySelector('.search-results').scrollHeight")
      assert_operator scroll_height, :>=, 2000 * 40,
                      "scroll extent should cover every row, got #{scroll_height}"

      # Rows further down are reachable and land at the right offset.
      page.execute_script(<<~'JS')
        var box = document.querySelector('.search-results');
        box.scrollTop = 40000;
        box.dispatchEvent(new Event('scroll', { bubbles: true }));
      JS
      tops = page.evaluate_script(
        "Array.from(document.querySelectorAll('.search-result-item')).map(function (e) { return parseInt(e.style.top, 10); })"
      )
      assert tops.any? { |t| t >= 39_000 },
             "expected rows positioned near the scrolled offset, got: #{tops.first(5).inspect}"
      assert_operator tops.length, :<, 100, "the window should stay bounded after scrolling"
    end

    # The hint is a zero-width decoration pinned at the end of the `def` line.
    # Monaco carries that position through an edit rather than re-deriving it,
    # so replacing the method — pasting over the selection is the usual way —
    # used to leave the hint at a column that now lands mid-token, rendering as
    # `def sho  GET /orders/:idw`. Nothing recomputed it, so it survived a save
    # and only cleared on reopen.
    def route_hint_columns
      page.evaluate_script(<<~'JS')
        (function () {
          var m = window.__mbeditorActiveEditor && window.__mbeditorActiveEditor.getModel();
          if (!m) return [];
          return m.getAllDecorations()
            .filter(function (d) {
              var o = d.options || {};
              return o.after && /route/.test(o.after.inlineClassName || '');
            })
            .map(function (d) { return { line: d.range.startLineNumber, col: d.range.startColumn }; });
        })()
      JS
    end

    test "a route hint follows its def line when the method is replaced" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item[data-path='app']").click
      find(".tree-item[data-path='app/controllers']").click
      find(".tree-item[data-path='app/controllers/orders_controller.rb']").click
      assert_selector ".monaco-editor", wait: 10

      hints = wait_for_condition("the route hint to be drawn") do
        found = route_hint_columns
        found if found.any?
      end
      index_hint = hints.find { |h| h["line"] == 2 }
      assert index_hint, "expected a hint on the `def index` line, got: #{hints.inspect}"
      assert_equal 12, index_hint["col"], "hint should sit at the end of `  def index`"

      # Replace the method with one whose `def` line is a different length.
      page.execute_script(<<~'JS')
        var ed = window.__mbeditorActiveEditor;
        ed.setSelection(new monaco.Range(2, 1, 4, 6));
        ed.trigger('keyboard', 'paste', { text: '      def index\n        head :ok\n      end' });
      JS

      moved = wait_for_condition("the hint to be redrawn at the new end of line") do
        found = route_hint_columns.find { |h| h["line"] == 2 }
        found if found && found["col"] == 16
      end
      assert_equal 16, moved["col"],
                   "the hint must track the rewritten line, not stay at its old column"
    end

    test "controller route hints can be switched off" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item[data-path='app']").click
      find(".tree-item[data-path='app/controllers']").click
      find(".tree-item[data-path='app/controllers/orders_controller.rb']").click
      assert_selector ".monaco-editor", wait: 10

      wait_for_condition("the route hint to be drawn") { route_hint_columns.any? || nil }

      find("button[title='Editor Preferences']").click
      find(".ide-settings-label", text: "Controller route hints", wait: 10)
        .find(:xpath, "..").find("input[type=checkbox]").click
      find(".ide-settings-modal-close").click
      assert_no_selector ".ide-settings-modal"

      # Back to the controller: the hints must be gone.
      find(".tab-item", text: "orders_controller.rb").click
      assert wait_for_condition("the hints to clear") { route_hint_columns.empty? || nil },
             "expected no route decorations once the preference is off"
    end

    # Sprockets puts every top-level name in one global scope, so the same
    # helper defined in two files is ordinary. The workspace lookup returns
    # both in scan order — alphabetical by path, unrelated to which one you
    # meant — so taking the first sent you out of the file you were reading.
    # Monaco's own provider resolves the local one, which is why this showed up
    # as jumping to the definition and then being taken somewhere else.
    # The cursor has to land *inside the symbol*, not merely on the line: an
    # off-by-a-few puts it in `return`, the lookup finds nothing, nothing
    # navigates, and a test asserting "we stayed put" passes for the wrong
    # reason. Returns the word Monaco resolved so the caller can assert on it.
    def run_js_goto(call_fragment, symbol)
      resolved = page.evaluate_script(<<~JS)
        (function () {
          var ed = window.__mbeditorActiveEditor;
          var m = ed.getModel();
          var lines = m.getValue().split('\\n');
          for (var i = 0; i < lines.length; i++) {
            if (lines[i].indexOf(#{call_fragment.to_json}) === -1) continue;
            var at = lines[i].indexOf(#{symbol.to_json});
            if (at === -1) continue;
            var pos = { lineNumber: i + 1, column: at + 2 };
            ed.setPosition(pos);
            var word = m.getWordAtPosition(pos);
            ed.getAction('mbeditor.gotoJsDefinition').run();
            return word ? word.word : null;
          }
          return null;
        })()
      JS
      assert_equal symbol, resolved,
                   "the cursor must sit inside #{symbol}, otherwise this test proves nothing"
      resolved
    end

    def active_tab_path
      page.evaluate_script(<<~'JS')
        (function () {
          var st = window.EditorStore.getState();
          var pane = st.panes[0];
          var tab = pane.tabs.filter(function (t) { return t.id === pane.activeTabId; })[0];
          return tab ? tab.path : null;
        })()
      JS
    end

    # The lookup response is stubbed rather than left to the real scan: ripgrep
    # walks in parallel, so which of the two files comes back first is not
    # deterministic, and a test that only exercises the bug when the ordering
    # happens to go one way passes on the broken code about half the time.
    # Ordering the other file first is exactly the case "take the first result"
    # got wrong.
    def stub_js_definition(results)
      page.execute_script(<<~JS)
        window.FileService.getJsDefinition = function () {
          return Promise.resolve({ results: #{results.to_json} });
        };
      JS
    end

    test "go to definition prefers the definition in the current file" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item[data-path='goto_here.js']").click
      assert_selector ".monaco-editor", wait: 10
      wait_for_formatted_value(matching: /callsLocal/)

      stub_js_definition([
                           { "file" => "aaa_goto_other.js", "line" => 1, "snippet" => "function sharedHelperXyz(a) {", "topLevel" => true },
                           { "file" => "goto_here.js",      "line" => 1, "snippet" => "function sharedHelperXyz(a) {", "topLevel" => true }
                         ])

      run_js_goto("return sharedHelperXyz(1)", "sharedHelperXyz")

      landed = wait_for_condition("go-to-definition to settle") do
        path = active_tab_path
        path if path
      end
      assert_equal "goto_here.js", landed,
                   "a name defined in this file must not navigate to another file's copy"
    end

    test "go to definition still leaves the file when the name is only defined elsewhere" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item[data-path='goto_here.js']").click
      assert_selector ".monaco-editor", wait: 10
      wait_for_formatted_value(matching: /callsRemote/)

      stub_js_definition([
                           { "file" => "aaa_goto_other.js", "line" => 4, "snippet" => "function onlyOverThereXyz() {", "topLevel" => true }
                         ])

      run_js_goto("return onlyOverThereXyz()", "onlyOverThereXyz")

      landed = wait_for_condition("go-to-definition to reach the other file") do
        path = active_tab_path
        path if path == "aaa_goto_other.js"
      end
      assert_equal "aaa_goto_other.js", landed
    end

    # Two other files declare the same top-level name and neither is the one
    # you are reading, so there is no basis for choosing — Monaco's peek list
    # asks instead. It is deliberately reached only here: Monaco merges
    # definition providers without deduping, so offering this list on an
    # ordinary jump would show one definition twice.
    test "go to definition offers a picker when several other files define the name" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item[data-path='goto_here.js']").click
      assert_selector ".monaco-editor", wait: 10
      wait_for_formatted_value(matching: /callsLocal/)

      stub_js_definition([
                           { "file" => "aaa_goto_other.js", "line" => 1, "snippet" => "function sharedHelperXyz(a) {", "topLevel" => true },
                           { "file" => "zzz_third.js",      "line" => 1, "snippet" => "function sharedHelperXyz(a) {", "topLevel" => true }
                         ])

      run_js_goto("return sharedHelperXyz(1)", "sharedHelperXyz")

      assert wait_for_condition("the definitions peek to open") {
        page.evaluate_script("!!document.querySelector('.monaco-editor .zone-widget')") || nil
      }, "expected a picker listing both candidates"

      assert_equal "goto_here.js", active_tab_path,
                   "the picker must not navigate anywhere until a choice is made"
    end

    # Both hover defects share one guard, isRealHoverPosition (editor_plugins.js):
    # it must reject a `#` comment (real token, wrong content) and any column
    # past the line's real text (a route-hint decoration's rendered space,
    # which is not part of the buffer). Asserted directly against the live
    # model, the same way isInsideErbTag is in erb_intellisense_system_test.rb
    # — hover-popup timing is not a deterministic thing to assert on.
    test "the hover guard rejects comments and decoration space, accepts real code" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "widget.rb").click
      assert_selector ".monaco-editor", wait: 10
      wait_for_formatted_value(matching: /prepare_data/)

      probe = page.evaluate_script(<<~'JS')
        (function () {
          var m = window.__mbeditorActiveEditor.getModel();
          var f = window.MbeditorEditorPlugins.isRealHoverPosition;
          return {
            // "  # prepare_data builds the payload" — column 6 sits inside
            // "prepare_data" but *after* the `#`, so this is only rejected if
            // comment membership comes from real tokenization, not "the word
            // looks fine".
            insideComment: f(m, { lineNumber: 2, column: 6 }),
            // "  def build" is 11 characters; a route hint's decoration text
            // renders past that, so a hover in that space reports a column
            // beyond the line's real length.
            pastLineEnd: f(m, { lineNumber: 3, column: 40 }),
            onRealWord: f(m, { lineNumber: 3, column: 8 })
          };
        })()
      JS

      assert_equal false, probe["insideComment"], "a word inside a # comment must not hover"
      assert_equal false, probe["pastLineEnd"], "a column past the real line length must not hover"
      assert_equal true, probe["onRealWord"], "a real word on a real line must still hover"
    end

    test "server-online heartbeat shows no offline indicator" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      assert_no_selector ".statusbar-offline"
    end

    test "ruby auto-end inserts nested closing line below the cursor line" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "nested_example.rb").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue(["class Demo", "    def call", "end"].join("\n"));
        editor.getModel().updateOptions({ insertSpaces: true, tabSize: 4 });
        editor.setPosition({ lineNumber: 2, column: editor.getModel().getLineMaxColumn(2) });
        editor.focus();
        window.MbeditorEditorPlugins.runRubyEnter(editor);
      JS

      expected = "class Demo\n    def call\n        \n    end\nend"
      wait_for_editor_value(expected)
      assert_equal({ "lineNumber" => 3, "column" => 9 }, active_editor_position)
    end

    test "ruby auto-end still inserts end when a sibling method follows below" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "nested_example.rb").click
      assert_selector ".monaco-editor", wait: 10

      # The everyday case: writing a NEW method above an existing one. The
      # sibling's `end` (same indent) must not be mistaken for the opener's.
      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue(["class Demo", "  def fresh", "", "  def existing", "  end", "end"].join("\n"));
        editor.getModel().updateOptions({ insertSpaces: true, tabSize: 2 });
        editor.setPosition({ lineNumber: 2, column: editor.getModel().getLineMaxColumn(2) });
        editor.focus();
        window.MbeditorEditorPlugins.runRubyEnter(editor);
      JS

      expected = "class Demo\n  def fresh\n    \n  end\n\n  def existing\n  end\nend"
      wait_for_editor_value(expected)
    end

    test "ruby auto-end skips insertion when the opener already has its own end" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "nested_example.rb").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue(["class Demo", "  def has_end", "  end", "end"].join("\n"));
        editor.getModel().updateOptions({ insertSpaces: true, tabSize: 2 });
        editor.setPosition({ lineNumber: 2, column: editor.getModel().getLineMaxColumn(2) });
        editor.focus();
        window.MbeditorEditorPlugins.runRubyEnter(editor);
      JS

      expected = "class Demo\n  def has_end\n    \n  end\nend"
      wait_for_editor_value(expected)
    end

    test "jsx auto-close inserts matching closing tag and preserves inner cursor position" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue("<div");
        editor.setPosition({ lineNumber: 1, column: editor.getModel().getLineMaxColumn(1) });
        editor.focus();
        editor.trigger('keyboard', 'type', { text: '>' });
      JS

      wait_for_editor_value("<div></div>")
      assert_equal({ "lineNumber" => 1, "column" => 6 }, active_editor_position)
    end

    test "erb auto-close inserts matching closing tag outside erb tags" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "view_example.html.erb").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue("<div");
        editor.setPosition({ lineNumber: 1, column: editor.getModel().getLineMaxColumn(1) });
        editor.focus();
        editor.trigger('keyboard', 'type', { text: '>' });
      JS

      wait_for_editor_value("<div></div>")
      assert_equal({ "lineNumber" => 1, "column" => 6 }, active_editor_position)
    end

    test "typing a closing tag opener completes the nearest unclosed tag in html" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "page_example.html").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue("<section>\n  <br>\n  <span>hi\n  ");
        editor.setPosition({ lineNumber: 4, column: editor.getModel().getLineMaxColumn(4) });
        editor.focus();
        editor.trigger('keyboard', 'type', { text: '<' });
        editor.trigger('keyboard', 'type', { text: '/' });
      JS

      wait_for_editor_value("<section>\n  <br>\n  <span>hi\n  </span>")
    end

    test "jsx auto-close completes a multi-line opener holding an arrow-function attribute" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue("<div\n  onClick={() => go()}\n");
        editor.setPosition({ lineNumber: 3, column: editor.getModel().getLineMaxColumn(3) });
        editor.focus();
        editor.trigger('keyboard', 'type', { text: '>' });
      JS

      wait_for_editor_value("<div\n  onClick={() => go()}\n></div>")
      assert_equal({ "lineNumber" => 3, "column" => 2 }, active_editor_position)
    end

    test "typing a closing tag opener skips past an arrow-function attribute in jsx" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        var editor = window.__mbeditorActiveEditor;
        editor.setValue("<button onClick={() => x}>hi\n  ");
        editor.setPosition({ lineNumber: 2, column: editor.getModel().getLineMaxColumn(2) });
        editor.focus();
        editor.trigger('keyboard', 'type', { text: '<' });
        editor.trigger('keyboard', 'type', { text: '/' });
      JS

      wait_for_editor_value("<button onClick={() => x}>hi\n  </button>")
    end

    test "linked editing pairs an opening tag with its closing tag" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      result = page.evaluate_script(<<~'JS')
        (function () {
          var editor = window.__mbeditorActiveEditor;
          editor.setValue("<section>\n  <p>hi</p>\n</section>");
          var ranges = window.MbeditorEditorPlugins
            .linkedEditingRanges(editor.getModel(), { lineNumber: 1, column: 4 });
          return {
            lines: (ranges && ranges.ranges || []).map(function (r) { return r.startLineNumber; }),
            columns: (ranges && ranges.ranges || []).map(function (r) { return r.startColumn; }),
            enabled: editor.getOption(window.monaco.editor.EditorOption.linkedEditing)
          };
        })()
      JS

      assert_equal [1, 3], result["lines"]
      assert_equal [2, 3], result["columns"]
      assert_equal true, result["enabled"]
    end

    test "jsx props completion offers props read through the props object" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      labels = page.evaluate_script(<<~'JS')
        (function () {
          var editor = window.__mbeditorActiveEditor;
          var monaco = window.monaco;
          monaco.typescript.javascriptDefaults.addExtraLib(
            "function Badge(props) { return props.label + props.tone; }\n",
            "file:///badge.js"
          );
          editor.setValue("function App() { return <Badge  />; }");
          var result = window.MbeditorEditorPlugins.jsxPropsProvider
            .provideCompletionItems(editor.getModel(), { lineNumber: 1, column: 32 });
          return (result && result.suggestions || []).map(function (s) { return s.label; });
        })()
      JS

      assert_equal %w[label tone], labels
    end

    test "tab key does not collapse multi-line selections in jsx" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      result = page.evaluate_script(<<~'JS')
        (function () {
          var editor = window.__mbeditorActiveEditor;
          var monaco = window.monaco;
          editor.setValue(["<div>", "<span>", "</span>"].join("\n"));

          var model = editor.getModel();
          editor.setSelection(new monaco.Selection(1, 1, 3, model.getLineMaxColumn(3)));
          var action = editor.getAction('mbeditor.emmet.expandAbbreviation');
          if (action && action.run) action.run();

          return {
            lineCount: model.getLineCount(),
            line1: model.getLineContent(1),
            line2: model.getLineContent(2),
            line3: model.getLineContent(3)
          };
        })()
      JS

      assert_equal 3, result["lineCount"]
      assert_match(/^\s*<div>\z/, result["line1"])
      assert_match(/^\s*<span>\z/, result["line2"])
      assert_match(/^\s*<\/span>\z/, result["line3"])
    end

    test "git blame toggle renders inline annotations" do
      repo_root = File.expand_path("../../..", __dir__)
      previous_workspace = @workspace

      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root = repo_root
        c.excluded_paths = %w[.git tmp log node_modules vendor/bundle]
      end

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "README.md", minimum: 1).first.click
      assert_selector ".monaco-editor", wait: 10

      find("button[title='Toggle Git Blame']").click
      assert_text "Loaded blame for", wait: 10

      header_count = page.evaluate_script(<<~JS)
        (function () {
          return document.querySelectorAll('.ide-blame-block-header').length;
        })()
      JS
      assert_operator header_count.to_i, :>, 0
    ensure
      Mbeditor.configure do |c|
        c.workspace_root = previous_workspace
      end
    end

    test "git panel refresh button spins while refreshing" do
      repo_root = File.expand_path("../../..", __dir__)
      previous_workspace = @workspace

      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root = repo_root
        c.excluded_paths = %w[.git tmp log node_modules vendor/bundle]
      end

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      find("button.statusbar-btn[title*='the git panel']").click
      assert_selector ".ide-git-right-panel", wait: 5

      page.execute_script(<<~'JS')
        window.GitService.fetchInfo = function () {
          return new Promise(function () {});
        };
      JS

      find("button[title='Refresh']").click
      assert_selector "button[title='Refresh'] i.codicon-modifier-spin", wait: 5
    ensure
      Mbeditor.configure do |c|
        c.workspace_root = previous_workspace
      end
    end

    # ── New feature tests ────────────────────────────────────────────────────────

    test "Ctrl+Shift+Z toggles zen mode hiding the sidebar" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # Sidebar visible initially — style.display is empty string (not 'none')
      sidebar_initially_visible = page.evaluate_script(
        "document.querySelector('.ide-sidebar') && document.querySelector('.ide-sidebar').style.display !== 'none'"
      )
      assert sidebar_initially_visible, "Sidebar should be visible before zen mode"

      find("body").send_keys([:control, :shift, "z"])

      assert_selector ".statusbar-zen-btn", wait: 5
      sidebar_hidden = page.evaluate_script("document.querySelector('.ide-sidebar') === null")
      assert sidebar_hidden, "Sidebar should be hidden in zen mode"

      find(".statusbar-zen-btn").click
      assert_no_selector ".statusbar-zen-btn", wait: 5
      sidebar_restored = page.evaluate_script("document.querySelector('.ide-sidebar') !== null")
      assert sidebar_restored, "Sidebar should be visible after exiting zen mode"
    end

    test "search panel toggle reveals replace input row" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      find(".ide-activity-btn[title='Search']").click

      assert_no_selector ".search-replace-row"

      find("button[title='Toggle Replace']").click
      assert_selector ".search-replace-row", wait: 5
      assert_selector ".search-replace-input", wait: 5

      find("button[title='Toggle Replace']").click
      assert_no_selector ".search-replace-row", wait: 5
    end

    test "file tab dirty dot clears after undoing all edits" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10

      # No dirty dot initially
      assert_no_selector ".tab-item.active .tab-dirty-dot"

      # Type a character to dirty the model
      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.focus();
        window.__mbeditorActiveEditor.trigger('keyboard', 'type', { text: 'x' });
      JS

      assert_selector ".tab-item.active .tab-dirty-dot", wait: 5

      # Undo the edit — AVI returns to cleanVersionId
      page.execute_script("window.__mbeditorActiveEditor.trigger('keyboard', 'undo', {})")

      assert_no_selector ".tab-item.active .tab-dirty-dot", wait: 5
    end

    test "file stays dirty-trackable after undo-history replay swaps the model" do
      seed_git_workspace_with_history("README.md", "# Hello\n")

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10

      # Wait for the background replay to swap in the history-bearing model.
      assert_replayed_model("README.md", "# Hello\n")

      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.focus();
        window.__mbeditorActiveEditor.trigger('keyboard', 'type', { text: 'x' });
      JS

      assert_selector ".tab-item.active .tab-dirty-dot", wait: 5
    end

    test "LRU eviction keeps Monaco model count at or below 15" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      all(".tree-item-name", text: "README.md").first.click
      assert_selector ".monaco-editor", wait: 10

      model_count = page.evaluate_script(<<~'JS')
        (function () {
          if (!window.monaco || !window.__mbeditorModels || !window.TabManager) return null;
          var MAX = 15;
          for (var i = 0; i < 20; i++) {
            var uri = window.monaco.Uri.parse('inmemory://lru_cap_' + i + '.rb');
            if (!window.monaco.editor.getModel(uri)) {
              window.monaco.editor.createModel('# ' + i, 'ruby', uri);
            }
            var m = window.monaco.editor.getModel(uri);
            window.__mbeditorModels['lru_cap_' + i + '.rb'] = {
              model: m,
              lastAccessed: Date.now() - (20 - i) * 1000,
              cleanVersionId: m.getAlternativeVersionId()
            };
            if (Object.keys(window.__mbeditorModels).length > MAX) {
              window.TabManager.evictLruModel();
            }
          }
          return Object.keys(window.__mbeditorModels).length;
        })()
      JS

      assert_operator model_count.to_i, :<=, 15, "Expected ≤ 15 cached models, got #{model_count}"
    end

    test "hovering a file tree item for 200 ms triggers prefetch" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      page.execute_script(<<~'JS')
        window.__prefetchPaths = [];
        var _origPrefetch = FileService.prefetch;
        FileService.prefetch = function (path) {
          window.__prefetchPaths.push(path);
          return _origPrefetch.call(this, path);
        };
      JS

      find(".tree-item-name", text: "README.md").hover
      sleep 0.35  # 200 ms debounce + margin

      prefetch_paths = page.evaluate_script("window.__prefetchPaths || []")
      assert_operator prefetch_paths.length, :>, 0, "Expected FileService.prefetch to be called on hover"
    end

    test "repeated search query uses client-side cache instead of network" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      find(".ide-activity-btn[title='Search']").click

      page.execute_script(<<~'JS')
        window.__searchNetworkCount = 0;
        var _origGet = window.axios.get;
        window.axios.get = function (url, config) {
          if (typeof url === 'string' && url.indexOf('/search') !== -1) {
            window.__searchNetworkCount++;
          }
          return _origGet.apply(this, arguments);
        };
        SearchService.invalidate();
      JS

      find(".search-input").set("User")
      sleep 0.8  # Debounce + first network request

      count_after_first = page.evaluate_script("window.__searchNetworkCount")
      assert_operator count_after_first, :>=, 1, "Expected at least one network request for first search"

      # Clear and reissue the same query — should be served from cache
      find(".search-input").set("")
      find(".search-input").set("User")
      sleep 0.8

      count_after_second = page.evaluate_script("window.__searchNetworkCount")
      assert_equal count_after_first, count_after_second,
                   "Second identical search should use cache with no new network request"
    end

    test "fetchPage loads a results page without throwing" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # The virtual-scroll loader calls SearchService.fetchPage directly (no UI
      # control), so drive it through its public interface. Capture both a
      # synchronous throw (the latent basePath ReferenceError) and any async
      # rejection so the failure message is informative.
      page.execute_script(<<~'JS')
        window.__fetchPageResult = null;
        try {
          Promise.resolve(SearchService.fetchPage('Hello', 0))
            .then(function (r) { window.__fetchPageResult = { ok: true, count: (r.results || []).length }; })
            .catch(function (e) { window.__fetchPageResult = { ok: false, error: String(e) }; });
        } catch (e) {
          window.__fetchPageResult = { ok: false, error: String(e) };
        }
      JS

      result = nil
      50.times do
        result = page.evaluate_script("window.__fetchPageResult")
        break if result
        sleep 0.1
      end

      assert result, "SearchService.fetchPage never settled"
      assert result["ok"], "SearchService.fetchPage threw instead of completing: #{result["error"]}"
    end

    test "monaco flags undefined variable used in jsx" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue(
          'function App() { return React.createElement(UndefinedComponent, null); }'
        );
      JS

      assert wait_for_monaco_marker(matching: /UndefinedComponent/),
             "Expected Monaco to flag 'UndefinedComponent' as undefined"
    end

    test "monaco does not flag user-defined window globals as undefined" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      # FileService is set on window by mbeditor's own JS before Monaco initialises —
      # same pattern as a sprockets-loaded component (e.g. LinkComponent).
      # It is NOT in the static shim, so only the dynamic window scan can declare it.
      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue(
          'FileService.getFile("x.js"); var y = TrulyUndefinedGlobal;'
        );
      JS

      assert wait_for_monaco_marker(matching: /TrulyUndefinedGlobal/),
             "Checker should flag TrulyUndefinedGlobal (confirms worker ran)"

      messages = page.evaluate_script(<<~'JS')
        (function () {
          var model = window.__mbeditorActiveEditor.getModel();
          return window.monaco.editor.getModelMarkers({ resource: model.uri })
            .map(function(m) { return m.message; });
        })()
      JS
      fs_errors = Array(messages).select { |m| m.match?(/FileService/) }
      assert_empty fs_errors,
                   "Expected no FileService errors (window global), got: #{fs_errors.inspect}"
    end

    test "monaco does not flag React or sprockets globals as undefined" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      # Mix a genuine undefined (TrulyUndefinedVar) with React so we know
      # when the checker has actually run before asserting React is clean.
      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue(
          'const { useState } = React; var x = TrulyUndefinedVar;'
        );
      JS

      assert wait_for_monaco_marker(matching: /TrulyUndefinedVar/),
             "Checker should flag TrulyUndefinedVar (confirms worker ran)"

      messages = page.evaluate_script(<<~'JS')
        (function () {
          var model = window.__mbeditorActiveEditor.getModel();
          return window.monaco.editor.getModelMarkers({ resource: model.uri })
            .map(function(m) { return m.message; });
        })()
      JS
      react_errors = Array(messages).select { |m| m.match?(/\bReact\b/) }
      assert_empty react_errors,
                   "Expected no React errors (sprockets global), got: #{react_errors.inspect}"
    end

    # ── Formatting ────────────────────────────────────────────────────────────

    test "formatting a jsx file indents with the editor's tab setting" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      # insertSpaces false is the default: the file must come back tab-indented.
      # Prettier used to read a separate prettierUseTabs pref that no settings
      # screen wrote, so this reprinted at two spaces whatever the user chose.
      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue("const A=()=>{\n  return <div   className='a'>{1}</div>;\n};\n");
      JS

      find("button[title='Format this document']").click

      formatted = wait_for_formatted_value(matching: /\n\t/)
      assert_match(/\n\treturn <div className="a">/, formatted,
                   "Expected tab-indented Prettier output, got: #{formatted.inspect}")
    end

    test "format all formats every open document and skips ones with no formatter" do
      File.write(File.join(@workspace, "styles.scss"), ".x{color:red}\n")
      File.write(File.join(@workspace, "plain.txt"), "no formatter here\n")

      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      # Double-click pins the tab; a single click opens a preview tab that the
      # next click replaces, so only the last file would still be open.
      find(".tree-item-name", text: "component.jsx").double_click
      assert_selector ".monaco-editor", wait: 10
      page.execute_script(%(window.__mbeditorActiveEditor.setValue("const A=()=>{return 1};\\n");))
      find(".tree-item-name", text: "styles.scss").double_click
      find(".tree-item-name", text: "plain.txt").double_click
      wait_for_condition("all three files to be open") do
        page.evaluate_script("EditorStore.getState().panes.reduce(function(n,p){return n+p.tabs.length},0)") >= 3
      end

      find("button[title='Format all open documents']").click

      contents = wait_for_condition("all open documents to settle") do
        result = page.evaluate_script(<<~'JS')
          (function () {
            var out = {};
            EditorStore.getState().panes.forEach(function (p) {
              p.tabs.forEach(function (t) { if (t.path) out[t.path] = t.content; });
            });
            return out;
          })()
        JS
        result if result["component.jsx"].to_s.include?("=>") && result["styles.scss"].to_s.include?("{\n")
      end

      assert_match(/const A = \(\) => \{/, contents["component.jsx"])
      assert_match(/\.x \{\n\tcolor: red;/, contents["styles.scss"])
      assert_equal "no formatter here\n", contents["plain.txt"],
                   "A file with no formatter must be left exactly as it was"
    end

    test "pasting inserts the clipboard byte-for-byte" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      # Nothing rewrites a paste — not Prettier, and not the re-indenter that
      # used to run here. Re-indenting recomputed every line from bracket depth
      # alone, which flattened JSX nesting and continuation lines; preserving
      # what was copied is the only behaviour that cannot destroy structure.
      # The two-space indentation below therefore survives verbatim, as do the
      # missing semicolons and the tight comma. The paste goes to whatever
      # ed.focus() focused: Monaco's input element changes between versions
      # (an IME textarea before 0.57, a native EditContext div since).
      page.execute_script(<<~'JS')
        (function () {
          var ed = window.__mbeditorActiveEditor;
          ed.getModel().setValue("");
          ed.setPosition({ lineNumber: 1, column: 1 });
          ed.focus();
          var dt = new DataTransfer();
          dt.setData('text/plain', "function greet(name){\n  if(name){\n    console.log('hi',name)\n  }\n}\n");
          document.activeElement
            .dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
        })()
      JS

      pasted = wait_for_formatted_value(matching: /console\.log/)
      assert_equal "function greet(name){\n  if(name){\n    console.log('hi',name)\n  }\n}\n", pasted,
                   "Expected the paste to arrive unchanged, got: #{pasted.inspect}"
    end

    # JSX nesting is the case the old re-indenter destroyed: its rules model
    # bracket depth, so every line of a pasted element collapsed to one level.
    test "pasting a jsx block keeps its relative indentation" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        (function () {
          var ed = window.__mbeditorActiveEditor;
          ed.getModel().setValue("");
          ed.setPosition({ lineNumber: 1, column: 1 });
          ed.focus();
          var dt = new DataTransfer();
          dt.setData('text/plain', "<Row>\n\t<Cell a={1} />\n\t<Cell b={2} />\n</Row>\n");
          document.activeElement
            .dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
        })()
      JS

      pasted = wait_for_formatted_value(matching: /Cell b/)
      assert_equal "<Row>\n\t<Cell a={1} />\n\t<Cell b={2} />\n</Row>\n", pasted,
                   "Expected the Cells to stay nested inside Row, got: #{pasted.inspect}"
    end

    test "a cancelled request does not report the server as offline" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      # The editor aborts requests constantly — superseded searches, hover and
      # completion providers, prefetches. Counting those as unreachable flashed
      # "Server offline" during ordinary actions like creating a file.
      still_online = page.evaluate_async_script(<<~'JS')
        var done = arguments[0];
        (async function () {
          for (var i = 0; i < 3; i++) {
            var c = new AbortController();
            var p = axios.get('/mbeditor/search', { params: { q: 'zz' + i }, signal: c.signal }).catch(function () {});
            c.abort();
            await p;
          }
          setTimeout(function () { done(FileService.isServerReachable()); }, 200);
        })();
      JS

      assert still_online, "Cancelled requests must not mark the server unreachable"
      assert_no_selector ".statusbar-offline"
    end

    test "monaco warns about unused local variable in javascript" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".tree-item-name", text: "component.jsx").click
      assert_selector ".monaco-editor", wait: 10

      page.execute_script(<<~'JS')
        window.__mbeditorActiveEditor.setValue(
          'function App() { var unusedThing = 42; return null; }'
        );
      JS

      # severity 4 = Monaco MarkerSeverity.Warning (not 8 = Error)
      assert wait_for_monaco_marker(matching: /unusedThing/, severity: 4),
             "Expected Monaco to show 'unusedThing' as a Warning (severity 4), not an Error"
    end

    test "test-result cache caps entry count and keeps the newest" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10

      counts = page.evaluate_script(<<~'JS')
        (function () {
          var prefix = window.__mbeditorTestCache.prefix;
          for (var i = 0; i < 60; i++) {
            localStorage.setItem(prefix + 'seed_' + i + '.rb', JSON.stringify({ ok: true, ts: i }));
          }
          var before = Object.keys(localStorage).filter(function (k) { return k.indexOf(prefix) === 0; }).length;
          window.__mbeditorTestCache.save('newest.rb', { ok: true, tests: [] });
          var keys = Object.keys(localStorage).filter(function (k) { return k.indexOf(prefix) === 0; });
          return { before: before, after: keys.length, hasNewest: keys.indexOf(prefix + 'newest.rb') !== -1 };
        })()
      JS

      assert_equal 60, counts["before"], "expected all 60 seeded entries present before capping"
      assert_operator counts["after"], :<=, 50, "expected the cache capped at 50 entries, got #{counts['after']}"
      assert counts["hasNewest"], "expected the just-saved entry to survive eviction"
    end

    private

    # Turn the tmp workspace into a git repo and pre-seed a stored undo history for
    # `rel_path`, so opening the file triggers the background history replay that
    # swaps the Monaco model out from under the editor.
    def seed_git_workspace_with_history(rel_path, content)
      Dir.chdir(@workspace) do
        system("git", "init", "--quiet", out: File::NULL, err: File::NULL)
        system("git", "config", "user.email", "test@example.com")
        system("git", "config", "user.name", "Test")
        system("git", "add", ".", out: File::NULL, err: File::NULL)
        system("git", "commit", "--quiet", "-m", "init", out: File::NULL, err: File::NULL)
      end
      branch = `git -C #{@workspace} rev-parse --abbrev-ref HEAD`.strip

      # base + ops must reproduce the file's on-disk content, or the replay bails out.
      # Current-format (v2) history: the base is the loaded file and the ops are
      # edits that type "x" and delete it again, so the replay lands back on the
      # on-disk content while still pushing ops (which is what makes the swap
      # observable). The legacy v1 shape — base "" plus the whole file as an
      # insert-at-origin op — is covered by FileHistoryServiceTest#read.
      branch_hash = Digest::SHA256.hexdigest(branch)[0, 16]
      file_hash   = Digest::SHA256.hexdigest(rel_path)[0, 16]
      hist_path   = File.join(@workspace, "tmp", "mbeditor_history", "#{branch_hash}_#{file_hash}.json")
      FileUtils.mkdir_p(File.dirname(hist_path))
      File.write(hist_path, JSON.dump(
        "v"    => Mbeditor::FileHistoryService::FORMAT_VERSION,
        "base" => content,
        "ops"  => [[1, 1, 1, 1, "x"], [1, 1, 1, 2, ""]],
        "t"    => Time.now.utc.iso8601
      ))
    end

    # Blocks until the replayed model (AVI > 1 because ops were pushed onto it) is
    # installed for `rel_path`, or fails if the replay never happens. Asserts the
    # resulting buffer matches the file on disk — the replayed initial load used to
    # be applied a second time, doubling the content (#92).
    def assert_replayed_model(rel_path, expected_content)
      deadline = Time.now + 10
      loop do
        avi = page.evaluate_script(<<~JS)
          (function () {
            var e = window.__mbeditorModels && window.__mbeditorModels[#{rel_path.to_json}];
            return e && e.model && !e.model.isDisposed() ? e.model.getAlternativeVersionId() : 0;
          })()
        JS
        break if avi.to_i > 1
        flunk "undo-history replay never swapped in a model for #{rel_path}" if Time.now > deadline
        sleep 0.1
      end
      assert_equal expected_content, active_editor_value,
        "editor buffer after replay should match the file on disk, not a duplicated copy"
    end

    def active_editor_value
      page.evaluate_script("window.__mbeditorActiveEditor && window.__mbeditorActiveEditor.getValue()")
    end

    def active_editor_position
      page.evaluate_script(<<~JS)
        (function () {
          var editor = window.__mbeditorActiveEditor;
          if (!editor) return null;
          var position = editor.getPosition();
          return position ? { lineNumber: position.lineNumber, column: position.column } : null;
        })()
      JS
    end

    def active_editor_language
      page.evaluate_script(<<~JS)
        (function () {
          var editor = window.__mbeditorActiveEditor;
          if (!editor || !editor.getModel) return null;
          var model = editor.getModel();
          return model ? model.getLanguageId() : null;
        })()
      JS
    end

    # Polls until a Monaco marker whose message matches +matching+ appears (or timeout).
    # Pass +severity:+ to additionally require a specific Monaco MarkerSeverity value
    # (4 = Warning, 8 = Error). Returns the marker hash on success, nil on timeout.
    def wait_for_monaco_marker(matching:, severity: nil, timeout: 10)
      deadline = Time.now + timeout
      loop do
        markers = page.evaluate_script(<<~JS)
          (function () {
            var editor = window.__mbeditorActiveEditor;
            var model = editor && editor.getModel && editor.getModel();
            if (!model) return [];
            return window.monaco.editor.getModelMarkers({ resource: model.uri })
              .map(function(m) { return { message: m.message, severity: m.severity }; });
          })()
        JS
        found = Array(markers).find do |m|
          m["message"].match?(matching) && (severity.nil? || m["severity"] == severity)
        end
        return found if found
        return nil if Time.now >= deadline
        sleep 0.2
      end
    end

    # Polls until `typeof <expr>` settles to something other than "undefined"
    # (the vendored collab bundle loads via a deferred <script>, so the global
    # may not exist on the first tick). Returns the final typeof string.
    def wait_for_global_typeof(expr, timeout: 10)
      deadline = Time.now + timeout
      loop do
        kind = page.evaluate_script("typeof #{expr}")
        return kind if kind != "undefined"
        return kind if Time.now >= deadline

        sleep 0.1
      end
    end

    # Polls until the JS expression evaluates truthy (or timeout). Returns the bool.
    def wait_for_js(expr, timeout: 10)
      deadline = Time.now + timeout
      loop do
        return true if page.evaluate_script("!!(#{expr})")
        return false if Time.now >= deadline

        sleep 0.1
      end
    end

    # Asserts the editor value equals +expected+ and stays that way for +hold+
    # seconds — catching a late, asynchronous clobber that a single read would miss.
    def assert_editor_value_stays(expected, hold: 1.5)
      deadline = Time.now + hold
      loop do
        value = active_editor_value
        assert_equal expected, value,
                     "editor value changed to #{value.inspect}; the shared buffer was clobbered"
        break if Time.now >= deadline

        sleep 0.1
      end
    end

    def wait_for_editor_value(expected, timeout: Capybara.default_max_wait_time)
      deadline = Time.now + timeout
      loop do
        value = active_editor_value
        return if value == expected
        raise "Timed out waiting for editor value to become #{expected.inspect}; got #{value.inspect}" if Time.now >= deadline

        sleep 0.05
      end
    end

    # Formatting is asynchronous (Prettier is lazy-loaded on first use), so poll
    # the buffer until it matches rather than guessing at a sleep.
    def wait_for_formatted_value(matching:, timeout: 20)
      wait_for_condition("editor content to match #{matching.inspect}", timeout: timeout) do
        value = active_editor_value
        value if value =~ matching
      end
    end

    def wait_for_condition(description, timeout: 20)
      deadline = Time.now + timeout
      loop do
        result = yield
        return result if result
        raise "Timed out waiting for #{description}" if Time.now >= deadline

        sleep 0.1
      end
    end

    def wait_for_editor_position(expected, timeout: Capybara.default_max_wait_time)
      deadline = Time.now + timeout
      loop do
        position = active_editor_position
        return if position == expected
        raise "Timed out waiting for editor position to become #{expected.inspect}; got #{position.inspect}" if Time.now >= deadline

        sleep 0.05
      end
    end
  end
end
