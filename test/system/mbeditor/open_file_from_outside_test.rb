# frozen_string_literal: true

require "system_test_helper"

module Mbeditor
  class OpenFileFromOutsideSystemTest < ActionDispatch::SystemTestCase
    driven_by :cuprite, options: MBEDITOR_CUPRITE_OPTIONS.dup

    def setup
      @workspace = Dir.mktmpdir("mbeditor_outside_")
      File.write(File.join(@workspace, "one.js"), (1..60).map { |n| "var a#{n} = #{n};\n" }.join)
      File.write(File.join(@workspace, "two.js"), (1..60).map { |n| "var b#{n} = #{n};\n" }.join)
      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root       = @workspace
        c.authenticate_with    = nil
      end
    end

    def teardown
      Capybara.reset_sessions!
      FileUtils.rm_rf(@workspace)
    end

    test "a file opens at a line from the URL, then over the channel in the tab it already has" do
      visit "/mbeditor?file=one.js&line=40&column=5"
      assert_text "Ln 40, Col 5", wait: 20
      assert_equal "/mbeditor", evaluate_script("location.pathname + location.search")

      execute_script(<<~JS)
        window.outside = new BroadcastChannel("mbeditor"); window.answers = [];
        outside.onmessage = function (e) { answers.push(e.data); };
        outside.postMessage({ type: "find", id: "1", path: "one.js" });
        outside.postMessage({ type: "find", id: "2", path: "two.js" });
      JS
      sleep 0.5
      answers = evaluate_script("answers")
      assert_equal([true, false], answers.map { |a| a["hasFile"] })

      execute_script("outside.postMessage({ type: 'open', editor: 'another tab', path: 'two.js', line: 7 })")
      execute_script("outside.postMessage({ type: 'open', editor: answers[0].editor, path: 'one.js', line: '12', column: '3' })")
      assert_text "Ln 12, Col 3", wait: 10
      assert_no_selector ".tab-item", text: "two.js"
    end
  end
end
