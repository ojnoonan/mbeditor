# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class AiBlobStoreTest < ActiveSupport::TestCase
    def setup
      @dir = Dir.mktmpdir("mbeditor_blobs_")
      @store = AiBlobStore.new(@dir)
    end

    def teardown
      FileUtils.rm_rf(@dir)
    end

    test "the id is git's blob sha1, binary-safe" do
      bytes = "caf\xC3\xA9\0\xFF\n".b
      path = File.join(@dir, "f")
      File.binwrite(path, bytes)

      assert_equal `git hash-object #{path}`.strip, @store.put(bytes)
    end

    test "find takes a unique hex prefix of at least seven characters" do
      id = @store.put("one\n")

      assert_equal "one\n", @store.find(id)
      assert_equal "one\n", @store.find(id[0, 7].upcase)
      assert_nil @store.find(id[0, 6])
      assert_nil @store.find("zzzzzzz")
      assert_nil @store.find("0" * 7)
      assert_nil @store.find(nil)
    end

    test "an ambiguous prefix finds nothing" do
      dir = File.join(@dir, AiBlobStore::DIR)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "abcdef1#{"0" * 33}"), "x")
      File.write(File.join(dir, "abcdef1#{"1" * 33}"), "y")

      assert_nil @store.find("abcdef1")
      assert_equal "x", @store.find("abcdef10")
    end

    test "put of a known blob stores nothing new and refreshes its age" do
      id = @store.put("one\n")
      path = File.join(@dir, AiBlobStore::DIR, id)
      File.utime(Time.at(0), Time.at(0), path)
      @store.put("one\n")

      assert_equal 1, Dir.children(File.join(@dir, AiBlobStore::DIR)).length
      assert_operator File.mtime(path).to_i, :>, 0
    end

    test "prune drops the oldest first until the total fits" do
      old = @store.put("a" * 10)
      mid = @store.put("b" * 10)
      new = @store.put("c" * 10)
      { old => 100, mid => 200, new => 300 }.each { |id, t| File.utime(Time.at(t), Time.at(t), File.join(@dir, AiBlobStore::DIR, id)) }

      @store.prune!(20)

      assert_nil @store.find(old)
      assert_equal "b" * 10, @store.find(mid)
      assert_equal "c" * 10, @store.find(new)
    end

    test "prune on a missing store is a no-op" do
      assert_nothing_raised { @store.prune! }
    end

    test "record_branch keeps every branch a blob was exported on" do
      id = @store.put("one\n")
      @store.record_branch([id], "main")
      @store.record_branch([id], "feature/x")
      @store.record_branch([id], "")
      @store.record_branch([id], "HEAD")

      assert_equal %w[main feature/x], @store.branches_for([id[0, 7]])
      assert_equal [], @store.branches_for(["abcdef0"])
      assert_equal [], @store.branches_for([id[0, 6]])
    end

    test "prune drops manifest keys whose blob is gone, and never the manifest itself" do
      keep = @store.put("keep\n")
      gone = @store.put("gone\n")
      @store.record_branch([keep, gone], "main")
      File.delete(File.join(@dir, AiBlobStore::DIR, gone))
      @store.prune!(0 + 1024)

      assert_equal ["main"], @store.branches_for([keep])
      assert_equal [], @store.branches_for([gone])
    end
  end
end
