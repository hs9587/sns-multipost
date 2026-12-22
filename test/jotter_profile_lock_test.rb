require_relative "test_helper"
require "jotter_profile_lock"

class JotterProfileLockTest < Minitest::Test
  def test_only_one_jotter_browser_owner_can_run
    Dir.mktmpdir do |root|
      path = File.join(root, "jotter.lock")
      second = nil
      first = SnsMultipost::JotterProfileLock.new(path).synchronize do
        second = SnsMultipost::JotterProfileLock.new(path).synchronize { flunk }
      end
      assert first
      refute second
      assert SnsMultipost::JotterProfileLock.new(path).synchronize { true }
    end
  end
end
