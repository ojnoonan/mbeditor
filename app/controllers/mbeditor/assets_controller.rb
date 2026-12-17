# frozen_string_literal: true

module Mbeditor
  # Serves the editor's own JS, CSS and fonts under the engine mount, so the
  # host needs no asset pipeline. A fresh Rails 8 app ships Propshaft, which
  # cannot run the `//= require` manifests and 500'd the editor page.
  #
  # Manifests are expanded the way Sprockets did it: required files in order,
  # then the manifest's own body, JS parts joined with Sprockets' semicolon rule
  # so the IIFE split across application_iife_head/tail still parses.
  class AssetsController < ApplicationController
    # GET-only static engine code. Rails' cross-origin <script> guard would
    # otherwise 422 every non-XHR JS response.
    skip_forgery_protection

    DIRS = %w[
      app/assets/javascripts app/assets/stylesheets
      vendor/assets/javascripts vendor/assets/stylesheets
    ].map { |dir| Engine.root.join(dir).to_s }.freeze

    REQUIRE = {
      ".js" => %r{^//= require (\S+)},
      ".css" => /^\s*\*= require (\S+)/
    }.freeze

    def show
      name = params[:path].to_s
      ext = File.extname(name)
      main = find(name)
      return head :not_found unless main

      files = (REQUIRE[ext] ? File.read(main).scan(REQUIRE[ext]).flatten.map { |req| find("#{req}#{ext}") } : []) << main
      return head :not_found if files.include?(nil)
      return unless stale?(last_modified: files.map { |f| File.mtime(f) }.max, public: false)

      send_data join(files, ext), disposition: "inline",
                                  type: ::Rack::Mime.mime_type(ext, "application/octet-stream")
    end

    private

    def find(name)
      if name == "actioncable.js"
        return defined?(ActionCable::Engine) && ActionCable::Engine.root.join("app/assets/javascripts/actioncable.js").to_s
      end

      DIRS.each do |dir|
        full = File.expand_path(name, dir)
        return full if full.start_with?("#{dir}/") && File.file?(full)
      end
      nil
    end

    def join(files, ext)
      return File.binread(files.first) if files.one?

      files.each_with_object(String.new) do |file, buf|
        source = File.binread(file)
        buf << source
        buf << (ext == ".js" && !source.rstrip.end_with?(";") ? ";\n" : "\n")
      end
    end
  end
end
