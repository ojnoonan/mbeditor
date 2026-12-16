# frozen_string_literal: true

require "system_test_helper"

module Mbeditor
  class LiveSiteSystemTest < ActionDispatch::SystemTestCase
    driven_by :cuprite, options: MBEDITOR_CUPRITE_OPTIONS.dup

    def setup
      @workspace = Dir.mktmpdir("mbeditor_live_site_")
      FileUtils.mkdir_p(File.join(@workspace, "app", "assets", "javascripts"))
      File.write(File.join(@workspace, "app", "assets", "javascripts", "cancel_button.js"), "var CancelButton = function () {};\n")
      Mbeditor.configure do |c|
        c.allowed_environments = %i[test development]
        c.workspace_root       = @workspace
        c.excluded_paths       = %w[.git tmp log]
        c.authenticate_with    = nil
      end
      @annotate = ActionView::Base.annotate_rendered_view_with_filenames
      ActionView::Base.annotate_rendered_view_with_filenames = true
    end

    def teardown
      ActionView::Base.annotate_rendered_view_with_filenames = @annotate
      Capybara.reset_sessions!
      FileUtils.rm_rf(@workspace)
    end

    test "a picked element becomes an AI reference naming its template and component" do
      visit "/mbeditor"
      assert_selector ".file-tree", wait: 10
      find(".statusbar-btn[title^='Live site']").click
      assert_selector ".ide-live-site", text: "That path is mbeditor itself", wait: 10

      find(".ide-live-site-path").set("/live_fixture").send_keys(:enter)
      within_frame(find(".ide-live-site-frame")) { assert_selector "button.cancel", wait: 10 }
      find(".ide-live-site button", text: "Pick").click
      within_frame(find(".ide-live-site-frame")) { find("button.cancel").click }

      assert_selector ".ai-panel .ai-composer .ai-ref", text: 'button.cancel "Cancel"', wait: 10
      find(".ai-composer textarea").send_keys("Rename it", :enter)
      assert_selector ".ai-message", text: '- element body > div.row > button.cancel "Cancel" in app/views/live_fixture/_row.html.erb; ' \
                                           "component CancelButton app/assets/javascripts/cancel_button.js:1"
    end
  end
end
