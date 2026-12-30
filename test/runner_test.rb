require_relative "test_helper"
require "runner"
require "config"
require "job_queue"
require "poster/all"
require "delivery_error"
require "stringio"

class RunnerTest < Minitest::Test
  def test_default_deferred_retry_delay_is_thirty_minutes
    assert_equal 30 * 60, SnsMultipost::Runner::DEFERRED_RETRY_DELAY
  end

  def test_exit_status_is_zero_when_all_jobs_succeed
    results = [[Object.new, :ok, {}], [Object.new, :ok, {}]]

    assert_equal 0, SnsMultipost::Runner.exit_status(results)
    assert_equal 0, SnsMultipost::Runner.exit_status([[Object.new, :deferred, {}]])
    assert_equal 0, SnsMultipost::Runner.exit_status([])
  end

  def test_exit_status_is_one_when_any_job_fails
    results = [[Object.new, :ok, {}], [Object.new, :failed, "error"]]

    assert_equal 1, SnsMultipost::Runner.exit_status(results)
  end

  def test_ok_and_failed_jobs_move_to_their_dirs
    Dir.mktmpdir do |dir|
      config = SnsMultipost::Config.new({ "dry_run" => true })
      q = SnsMultipost::JobQueue.new(dir)
      q.enqueue(SnsMultipost::Job.new(sns: "fedibird", text: "a"))
      q.enqueue(SnsMultipost::Job.new(sns: "unknown-sns", text: "b"))

      results = SnsMultipost::Runner.new(config: config, queue: q).run

      assert_equal 2, results.size
      assert_equal 1, Dir[File.join(dir, "done", "*.json")].size
      assert_equal 1, Dir[File.join(dir, "failed", "*.json")].size
      failed = JSON.parse(File.read(Dir[File.join(dir, "failed", "*.json")].first))
      assert_match(/poster 未実装/, failed["last_error"])
    end
  end

  def test_finished_job_is_reported_even_if_the_next_job_interrupts_the_batch
    Dir.mktmpdir do |dir|
      name = "streamed-result-test"
      output = StringIO.new
      now = Time.new(2026, 12, 31, 5, 15, 2, "+09:00")
      klass = Class.new(SnsMultipost::Poster::Base) do
        def perform(job)
          raise Interrupt if job.text == "interrupt"

          { posted: true }
        end
      end
      SnsMultipost::Poster::REGISTRY[name] = klass
      queue = SnsMultipost::JobQueue.new(dir)
      first = File.basename(queue.enqueue(SnsMultipost::Job.new(sns: name, text: "first"), now: now))
      second = File.basename(queue.enqueue(SnsMultipost::Job.new(sns: name, text: "interrupt"), now: now + 1))
      runner = SnsMultipost::Runner.new(config: SnsMultipost::Config.new({}), queue: queue)

      assert_raises(Interrupt) do
        runner.run { |*result| SnsMultipost::Runner.write_result(output, *result, now: now) }
      end

      assert File.file?(File.join(dir, "done", first))
      assert File.file?(File.join(dir, "queue", second))
      assert_includes output.string, "ok\t#{name}\t#{first}\t#{now.iso8601}\t{:posted=>true}"
      refute_includes output.string, second
    ensure
      SnsMultipost::Poster::REGISTRY.delete(name)
    end
  end

  def test_marks_delivery_unknown_failure_in_job
    Dir.mktmpdir do |dir|
      name = "unknown-delivery-test"
      klass = Class.new(SnsMultipost::Poster::Base) do
        def perform(_job)
          raise SnsMultipost::DeliveryUnknownError, "confirmation timed out"
        end
      end
      SnsMultipost::Poster::REGISTRY[name] = klass
      config = SnsMultipost::Config.new({ "dry_run" => false })
      queue = SnsMultipost::JobQueue.new(dir)
      queue.enqueue(SnsMultipost::Job.new(sns: name, text: "a"))

      SnsMultipost::Runner.new(config: config, queue: queue).run

      failed = JSON.parse(File.read(Dir[File.join(dir, "failed", "*.json")].first))
      assert_equal "unknown", failed["delivery_state"]
      assert_match(/DeliveryUnknownError/, failed["last_error"])
    ensure
      SnsMultipost::Poster::REGISTRY.delete(name)
    end
  end

  def test_defers_safe_pre_submission_failure_once_then_fails
    Dir.mktmpdir do |dir|
      name = "deferred-retry-test"
      klass = Class.new(SnsMultipost::Poster::Base) do
        def perform(_job)
          raise SnsMultipost::DeferredRetryError, "savepoint unavailable"
        end
      end
      SnsMultipost::Poster::REGISTRY[name] = klass
      now = Time.new(2026, 11, 10, 6, 0, 0, "+09:00")
      config = SnsMultipost::Config.new({ "dry_run" => false })
      queue = SnsMultipost::JobQueue.new(dir)
      queue.enqueue(SnsMultipost::Job.new(sns: name, text: "a"))
      runner = SnsMultipost::Runner.new(
        config: config, queue: queue, clock: -> { now }, deferred_retry_delay: 600)

      first = runner.run

      assert_equal :deferred, first.first[1]
      assert_empty Dir[File.join(dir, "failed", "*.json")]
      assert_empty queue.pending(now: now + 599)
      due = queue.pending(now: now + 600)
      assert_equal 1, due.size

      second = runner.run(due)

      assert_equal :failed, second.first[1]
      failed = JSON.parse(File.read(Dir[File.join(dir, "failed", "*.json")].first))
      assert_equal 2, failed["attempts"]
      assert_nil failed["retry_after"]
      assert_nil failed["delivery_state"]
    ensure
      SnsMultipost::Poster::REGISTRY.delete(name)
    end
  end
end
