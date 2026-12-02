# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class WithoutReloadLockTest < Minitest::Test
    def interlock
      ActiveSupport::Dependencies.interlock
    end

    def shares
      interlock.raw_state { |state| state.transform_values { |t| t[:sharing] } }
    end

    def test_reload_runs_while_a_request_waits_then_the_share_is_restored
      parked  = Queue.new
      resume  = Queue.new
      hold    = Queue.new
      events  = Queue.new

      a = Thread.new do
        interlock.running do
          Mbeditor.without_reload_lock do
            parked << true
            resume.pop
          end
          events << :a_resumed
          hold.pop
        end
      end
      parked.pop

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert Thread.new { interlock.unloading { events << :unloaded } }.join(2), "reload blocked behind a waiting request"
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
      assert_equal :unloaded, events.pop

      resume << true
      assert_equal :a_resumed, events.pop

      # A holds its share again, so a reload started now has to wait for it.
      c = Thread.new { interlock.unloading { events << :c_unloaded } }
      refute c.join(0.3), "reload ran while the restored share was still held"
      hold << true
      assert c.join(2)
      a.join(2)
    end

    def test_a_thread_holding_no_share_just_yields
      assert_equal :ok, Mbeditor.without_reload_lock { :ok }
      refute shares.key?(Thread.current)
    end
  end
end
