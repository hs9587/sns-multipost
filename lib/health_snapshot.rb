require "time"
require "timeout"
require_relative "job_history"
require_relative "job_queue"
require_relative "task_runner"
require_relative "task_status"
require_relative "jotter_hold_runtime"

module SnsMultipost
  class HealthSnapshot
    def initialize(root:, task_name: "sns-multipost", clock: -> { Time.now }, task_query: nil,
                   health_task_name: "sns-multipost-health", health_task_query: nil,
                   task_timeout: 10)
      @root = File.expand_path(root)
      @task_name = task_name
      @clock = clock
      @task_query = task_query || -> { TaskStatus.query(@task_name, timeout: task_timeout) }
      @custom_task_query = !task_query.nil?
      @health_task_name = health_task_name
      @health_task_query = health_task_query
      @task_timeout = task_timeout
      @task_mutex = Mutex.new
    end

    def build(server_state:)
      now = @clock.call
      task = safe_task
      runner = TaskRunner.load_status(@root)
      history = JobHistory.snapshot(
        done_directory: File.join(@root, "done"),
        failed_directory: File.join(@root, "failed"))
      deferred = JobQueue.new(@root, create_directories: false).deferred(now: now)
      {
        "status" => overall_status(task, runner, history),
        "server_time" => now.iso8601,
        "server" => server_state,
        "health_task" => safe_health_task,
        "task" => task,
        "jotter_hold" => {
          "enabled" => JotterHoldRuntime.enabled?(@root),
          "running" => JotterHoldRuntime.running?(@root),
          "failed" => JotterHoldRuntime.failed?(@root)
        },
        "runner" => runner,
        "jobs" => {
          "latest_done" => history[:latest_done],
          "latest_done_at" => history[:latest_done_timestamp],
          "recent_failed_count" => history[:failed_jobs].length,
          "recent_failed" => history[:failed_jobs].first(3).map do |name|
            JobHistory.job_label(history, name)
          end,
          "deferred_count" => deferred.length,
          "deferred" => deferred.first(3).map do |job|
            { "name" => File.basename(job.path), "retry_after" => job.retry_after }
          end
        }
      }
    end

    private

    def safe_task
      task = Timeout.timeout(@task_timeout + 1) do
        @task_mutex.synchronize do
          if @custom_task_query
            Timeout.timeout(@task_timeout) { @task_query.call }
          else
            @task_query.call
          end
        end
      end.dup
      task["NextRunTime"] = TaskStatus.effective_next_run(task)
      task
    rescue Timeout::Error
      {
        "TaskName" => @task_name,
        "error" => "Windowsタスクの状態取得または待機が#{@task_timeout + 1}秒以内に完了しませんでした"
      }
    rescue StandardError => e
      { "TaskName" => @task_name, "error" => e.message }
    end

    def safe_health_task
      return { "TaskName" => @health_task_name, "registered" => nil } unless @health_task_query

      status = Timeout.timeout(@task_timeout) { @health_task_query.call }
      return { "TaskName" => @health_task_name, "registered" => false } unless status

      { "registered" => true }.merge(status)
    rescue Timeout::Error
      {
        "TaskName" => @health_task_name,
        "registered" => nil,
        "error" => "監視サーバー用Windowsタスクの状態取得が#{@task_timeout}秒以内に完了しませんでした"
      }
    rescue StandardError => e
      { "TaskName" => @health_task_name, "registered" => nil, "error" => e.message }
    end

    def overall_status(task, runner, history)
      return "error" if task["error"]
      return "failed" if history[:failed_jobs].any?
      return "failed" if runner.dig("last_run", "overall_exit").to_i != 0
      return "disabled" if task["State"] == "Disabled"

      "ok"
    end
  end
end
