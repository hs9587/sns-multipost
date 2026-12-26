require "fileutils"
require "rbconfig"
require_relative "jotter_hold_runtime"
require_relative "jotter_profile_lock"

module SnsMultipost
  class JotterHoldControl
    def initialize(root:, ruby_path: RbConfig.ruby,
                   sleeper: ->(seconds) { sleep(seconds) }, spawner: nil,
                   logger: ->(message) { warn message })
      @root = File.expand_path(root)
      @ruby_path = File.expand_path(ruby_path)
      @sleeper = sleeper
      @spawner = spawner || method(:spawn_daemon)
      @logger = logger
    end

    def enable
      JotterHoldRuntime.set_enabled(@root, true)
      ensure_running(force: true)
    end

    def disable
      JotterHoldRuntime.set_enabled(@root, false)
      stop
    end

    def pause
      stop
    end

    def ensure_running(force: false)
      return false unless JotterHoldRuntime.enabled?(@root)
      return false if JotterHoldRuntime.running?(@root)
      return false if JotterHoldRuntime.failed?(@root) && !force

      JotterHoldRuntime.remove(@root)
      JotterHoldRuntime.clear_stop(@root)
      FileUtils.mkdir_p(File.join(@root, "logs"))
      @spawner.call
      wait_until_running
      true
    end

    def stop
      state = JotterHoldRuntime.load(@root)
      return false if state.empty?
      unless JotterHoldRuntime.process_alive?(state["pid"])
        JotterHoldRuntime.remove(@root)
        return false
      end

      JotterHoldRuntime.request_stop(@root)
      180.times do
        unless JotterHoldRuntime.process_alive?(state["pid"])
          JotterHoldRuntime.remove(@root, pid: state["pid"])
          return true
        end
        @sleeper.call(1)
      end
      raise "Jotterウォレット常駐を180秒以内に停止できませんでした"
    ensure
      JotterHoldRuntime.clear_stop(@root) unless JotterHoldRuntime.running?(@root)
    end

    def with_jotter_access
      managed = JotterHoldRuntime.enabled?(@root)
      stop if managed && JotterHoldRuntime.running?(@root)
      JotterProfileLock.new(JotterHoldRuntime.lock_path(@root)).synchronize { yield }
    ensure
      if managed && JotterHoldRuntime.enabled?(@root)
        begin
          ensure_running
        rescue StandardError => e
          @logger.call("Jotterウォレット常駐を再開できません: #{e.message}")
        end
      end
    end

    private

    def spawn_daemon
      log = File.open(File.join(@root, "logs", "jotter-hold.log"), "ab")
      pid = Process.spawn(
        @ruby_path, File.join(@root, "bin", "jotter_wallet_hold_daemon"),
        chdir: @root, out: log, err: [:child, :out], new_pgroup: true)
      Process.detach(pid)
      pid
    ensure
      log&.close
    end

    def wait_until_running
      100.times do
        return true if JotterHoldRuntime.running?(@root)
        @sleeper.call(0.1)
      end
      raise "Jotterウォレット常駐の起動を確認できません。logs/jotter-hold.logを確認してください"
    end
  end
end
