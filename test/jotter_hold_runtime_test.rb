require_relative "test_helper"
require "jotter_hold_runtime"

class JotterHoldRuntimeTest < Minitest::Test
  def test_mode_is_persistent_and_summary_distinguishes_disabled_and_stopped
    Dir.mktmpdir do |root|
      refute SnsMultipost::JotterHoldRuntime.enabled?(root)
      assert_equal "Jotterウォレット常駐: 無効",
                   SnsMultipost::JotterHoldRuntime.summary(root)

      SnsMultipost::JotterHoldRuntime.set_enabled(root, true)
      assert SnsMultipost::JotterHoldRuntime.enabled?(root)
      assert_equal "Jotterウォレット常駐: 有効・停止中",
                   SnsMultipost::JotterHoldRuntime.summary(root)

      SnsMultipost::JotterHoldRuntime.set_enabled(root, false)
      refute SnsMultipost::JotterHoldRuntime.enabled?(root)
    end
  end

  def test_runtime_state_and_cooperative_stop_marker
    Dir.mktmpdir do |root|
      state = { "pid" => Process.pid, "started_at" => "2026-12-22T06:00:00+09:00" }
      SnsMultipost::JotterHoldRuntime.save(root, state)
      assert_equal state, SnsMultipost::JotterHoldRuntime.load(root)
      assert SnsMultipost::JotterHoldRuntime.running?(root)

      SnsMultipost::JotterHoldRuntime.request_stop(root)
      assert SnsMultipost::JotterHoldRuntime.stop_requested?(root)
      SnsMultipost::JotterHoldRuntime.clear_stop(root)
      refute SnsMultipost::JotterHoldRuntime.stop_requested?(root)
      assert SnsMultipost::JotterHoldRuntime.remove(root, pid: Process.pid)
      assert_empty SnsMultipost::JotterHoldRuntime.load(root)
    end
  end
end
