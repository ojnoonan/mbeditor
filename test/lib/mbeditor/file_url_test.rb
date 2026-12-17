# frozen_string_literal: true

require 'test_helper'

module Mbeditor
  class FileUrlTest < ActiveSupport::TestCase
    setup do
      @root = File.realpath(Dir.mktmpdir)
      @before = %i[workspace_root allowed_environments mount_path].to_h { |k| [k, Mbeditor.configuration.public_send(k)] }
      Mbeditor.configure do |c|
        c.workspace_root = @root
        c.allowed_environments = %i[test]
        c.mount_path = '/editor'
      end
      @file = File.join(@root, 'a b.js').tap { |f| File.write(f, 'x') }
    end

    teardown do
      @before.each { |k, v| Mbeditor.configuration.public_send(:"#{k}=", v) }
      FileUtils.rm_rf(@root)
    end

    test 'names the file relative to the workspace, with the line' do
      assert_equal '/editor?column=2&file=a+b.js&line=3', Mbeditor.file_url(@file, line: 3, column: 2)
      assert_equal '/editor?file=a+b.js', Mbeditor.file_url(Pathname(@file))
    end

    test 'is nil outside the workspace, for a missing file and where the editor is not served' do
      assert_nil Mbeditor.file_url(__FILE__)
      assert_nil Mbeditor.file_url(File.join(@root, 'gone.js'))
      Mbeditor.configuration.allowed_environments = %i[development]

      assert_nil Mbeditor.file_url(@file)
    end
  end
end
