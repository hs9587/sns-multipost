require "json"
require_relative "atomic_file"

module SnsMultipost
  module JotterHoldRuntime
    module_function

    MODE_FILE = "jotter_hold_mode.json"
    STATE_FILE = "jotter_hold_runtime.json"
    STOP_FILE = "jotter_hold.stop"

    def enabled?(root)
      JSON.parse(File.read(mode_path(root)))["enabled"] == true
    rescue Errno::ENOENT, JSON::ParserError
      false
    end

    def set_enabled(root, enabled)
      AtomicFile.write(mode_path(root), JSON.pretty_generate("enabled" => !!enabled) + "\n")
    end

    def load(root)
      JSON.parse(File.read(state_path(root)))
    rescue Errno::ENOENT, JSON::ParserError
      {}
    end

    def save(root, state)
      AtomicFile.write(state_path(root), JSON.pretty_generate(state) + "\n")
    end

    def remove(root, pid: nil)
      state = load(root)
      return false if pid && state["pid"].to_i != pid.to_i

      File.delete(state_path(root)) if File.exist?(state_path(root))
      true
    end

    def running?(root)
      state = load(root)
      process_alive?(state["pid"])
    end

    def failed?(root)
      !load(root)["failed_at"].to_s.empty?
    end

    def request_stop(root)
      AtomicFile.write(stop_path(root), "stop\n")
    end

    def stop_requested?(root)
      File.exist?(stop_path(root))
    end

    def clear_stop(root)
      File.delete(stop_path(root)) if File.exist?(stop_path(root))
    end

    def process_alive?(pid)
      Process.kill(0, Integer(pid))
      true
    rescue Errno::ESRCH, ArgumentError, TypeError
      false
    rescue Errno::EPERM
      true
    end

    def summary(root)
      return "Jotterウォレット常駐: 無効" unless enabled?(root)

      if running?(root)
        "Jotterウォレット常駐: 稼働中"
      elsif failed?(root)
        "Jotterウォレット常駐: 起動失敗（自動再起動停止）"
      else
        "Jotterウォレット常駐: 有効・停止中"
      end
    end

    def mode_path(root)
      File.join(File.expand_path(root), "state", MODE_FILE)
    end

    def state_path(root)
      File.join(File.expand_path(root), "state", STATE_FILE)
    end

    def stop_path(root)
      File.join(File.expand_path(root), "state", STOP_FILE)
    end

    def lock_path(root)
      File.join(File.expand_path(root), "state", "jotter_profile.lock")
    end
  end
end
