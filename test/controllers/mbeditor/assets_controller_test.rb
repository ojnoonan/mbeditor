# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class AssetsControllerTest < ActionDispatch::IntegrationTest
    setup { Mbeditor.configure { |c| c.allowed_environments = %i[test development] } }

    test "application.js is the manifest's files concatenated in order" do
      get "/mbeditor/assets/mbeditor/application.js"

      assert_response :ok
      assert_includes response.content_type, "javascript"
      head = response.body.index("(function(React, ReactDOM) {")
      app = response.body.index("MbeditorApp")
      tail = response.body.index("window.SearchService = SearchService;")
      assert head && app && tail && head < app && app < tail, "IIFE head, components, tail out of order"
    end

    test "application.css inlines its required stylesheets" do
      get "/mbeditor/assets/mbeditor/application.css"

      assert_response :ok
      assert_includes response.content_type, "css"
      assert_includes response.body, ".git-sync-status"
      assert_includes response.body, File.binread(Engine.root.join("app/assets/stylesheets/mbeditor/glass.css"))
    end

    test "serves vendored libraries and actioncable" do
      get "/mbeditor/assets/react.min.js"
      assert_response :ok
      get "/mbeditor/assets/actioncable.js"
      assert_response :ok
    end

    test "404s outside the asset directories" do
      get "/mbeditor/assets/../../../Gemfile"
      assert_response :not_found
      get "/mbeditor/assets/nope.js"
      assert_response :not_found
    end
  end
end
