require_relative "test_helper"
require "jotter_hold_control"

class JotterHoldControlTest < Minitest::Test
  def test_managed_hold_stops_for_jotter_and_restarts_after_error
    Dir.mktmpdir do |root|
      events = []
      SnsMultipost::JotterHoldRuntime.set_enabled(root, true)
      SnsMultipost::JotterHoldRuntime.save(root, "pid" => Process.pid)
      control = SnsMultipost::JotterHoldControl.new(root: root, logger: ->(_message) {})
      control.define_singleton_method(:stop) do
        events << :stop
        SnsMultipost::JotterHoldRuntime.remove(root)
      end
      control.define_singleton_method(:ensure_running) do
        events << :start
        true
      end

      error = assert_raises(RuntimeError) do
        control.with_jotter_access do
          events << :post
          raise "posting failed"
        end
      end

      assert_equal "posting failed", error.message
      assert_equal %i[stop post start], events
    end
  end

  def test_disabled_mode_only_serializes_jotter_profile
    Dir.mktmpdir do |root|
      events = []
      control = SnsMultipost::JotterHoldControl.new(root: root)
      assert control.with_jotter_access { events << :post }
      assert_equal [:post], events
      refute SnsMultipost::JotterHoldRuntime.enabled?(root)
    end
  end
end
