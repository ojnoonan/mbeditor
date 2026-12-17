# frozen_string_literal: true

require "mbeditor/version"
require "mbeditor/configuration"
require "mbeditor/mount_path"
require "mbeditor/route_map"
require "mbeditor/private_routes"
require "mbeditor/editor_bootstrap"
require "mbeditor/ruby_lsp_client"
require "mbeditor/exception_log"
require "mbeditor/audit_log"
require "mbeditor/reload_lock"
require "mbeditor/engine"

module Mbeditor
  class << self
    attr_writer :configuration

    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration)
    end

    # URL that opens +path+ (absolute) at +line+ in the editor, for other dev tools in the host app
    # (react-manifest-rails' error overlay). nil when the editor is not served in this environment or
    # the file is outside the workspace. An editor that is already open takes the same request over the
    # "mbeditor" BroadcastChannel: see MbeditorApp.js.
    def file_url(path, line: nil, column: nil)
      return unless Array(configuration.allowed_environments).map(&:to_sym).include?(Rails.env.to_sym)

      Rails.application.try(:reload_routes_unless_loaded) # Rails 8 draws routes lazily; the mount path comes from them
      mount = configuration.mount_path || MountPath.cached or return
      root = File.realpath(WorkspaceRootResolver.call.to_s) + File::SEPARATOR
      file = File.realpath(path.to_s)
      return unless file.start_with?(root)

      "#{mount}?#{{ file: file.delete_prefix(root), line: line, column: column }.compact.to_query}"
    rescue SystemCallError
      nil
    end
  end
end

MBEditor = Mbeditor unless defined?(MBEditor)
