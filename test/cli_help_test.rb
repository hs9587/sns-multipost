require_relative "test_helper"
require "open3"
require "rbconfig"
require "cli"

class CliHelpTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  COMMANDS = %w[browser_login cleanup dryrun_titles failed_jobs health health_server jotter_media_smoke jotter_wallet_hold jotter_wallet_smoke jotter_wallet_verify mixi2_smoke post retry run_queue task task_run threads_auth watch whoami].freeze

  def run_cli(command, *args)
    Open3.capture3(
      RbConfig.ruby, File.join(ROOT, "bin", command), *args,
      chdir: ROOT)
  end

  def test_all_commands_support_long_and_short_help
    COMMANDS.each do |command|
      %w[--help -h].each do |flag|
        stdout, stderr, status = run_cli(command, flag)
        assert status.success?, "#{command} #{flag}: #{stderr}"
        assert_includes stdout, "Usage: ruby bin/#{command}"
        assert_empty stderr
      end
    end
  end

  def test_unknown_option_prints_usage_and_exits_two
    _stdout, stderr, status = run_cli("post", "--unknown")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "Usage: ruby bin/post"
  end

  def test_watch_help_describes_sync_only
    stdout, _stderr, status = run_cli("watch", "--help")
    assert status.success?
    assert_includes stdout, "--sync-only"
    assert_includes stdout, "--rewind COUNT"
    assert_includes stdout, "キューを作らず監視基準だけ最新へ進める"
    assert_includes stdout, "次の通常実行で直近投稿を再検出"
    assert_includes stdout, "この後に ruby bin/run_queue"
    assert_includes stdout, "別のwatch、post、run_queue、retryが実行中"
    assert_includes stdout, "完成済み投稿先を重複させず同じ監視バッチを再開"
    assert_includes stdout, "最新40件まで"
    assert_includes stdout, "古い投稿は取り込みません"
  end

  def test_watch_rewind_rejects_invalid_or_conflicting_options_before_loading_config
    _stdout, stderr, status = run_cli("watch", "--rewind", "0")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "COUNTは1以上40以下"

    _stdout, stderr, status = run_cli("watch", "--sync-only", "--rewind", "1")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "同時に指定できません"
  end

  def test_run_queue_help_explains_watch_precondition
    stdout, _stderr, status = run_cli("run_queue", "--help")
    assert status.success?
    assert_includes stdout, "先に ruby bin/watch"
    assert_includes stdout, "Bloggerは本文をAPI投稿"
    assert_includes stdout, "Chromeを操作できるログオン中の実行環境"
    assert_includes stdout, "結果不明の投稿POSTは二重投稿防止のため再送しません"
    assert_includes stdout, "Jotterの送信前セーブポイント復元失敗"
    assert_includes stdout, "30分後の定期実行へ1回保留"
  end

  def test_task_help_explains_cross_shell_status_and_switches
    stdout, _stderr, status = run_cli("task", "--help")
    assert status.success?
    assert_includes stdout, "--task NAME"
    assert_includes stdout, "PowerShell、コマンドプロンプト、Git Bash"
    assert_includes stdout, "enable"
    assert_includes stdout, "disable"
    assert_includes stdout, "enはenable"
    assert_includes stdout, "disはdisable"
    assert_includes stdout, "register"
    assert_includes stdout, "unregister"
    assert_includes stdout, "--runner PATH"
    assert_includes stdout, "--ruby PATH"
    assert_includes stdout, "--minutes N"
    assert_includes stdout, "省略すると状態を読み取るだけ"
    assert_includes stdout, "タスク登録だけを解除"
    assert_includes stdout, "すでに希望する状態なら変更せず"
    assert_includes stdout, "実行中の処理は強制終了しません"
    assert_includes stdout, "安全な自動再試行を待っているジョブ"
    assert_includes stdout, "--jotter-hold"
    assert_includes stdout, "--no-jotter-hold"
    assert_includes stdout, "投稿時だけ停止して処理後に再開"
    assert_includes stdout, "再指定してください"
  end

  def test_task_run_help_explains_exit_tracking
    stdout, _stderr, status = run_cli("task_run", "--help")
    assert status.success?
    assert_includes stdout, "watchが失敗しても"
    assert_includes stdout, "終了コード1"
    assert_includes stdout, "自動retryは行いません"
  end

  def test_health_help_explains_read_only_server_and_bind_choices
    stdout, _stderr, status = run_cli("health", "--help")
    assert status.success?
    assert_includes stdout, "start home"
    assert_includes stdout, "start nebula"
    assert_includes stdout, "register"
    assert_includes stdout, "unregister"
    assert_includes stdout, "config.ymlの読取り"
    assert_includes stdout, "ファイアウォール変更"
  end

  def test_task_rejects_invalid_action_before_changing_task
    [["start"], ["enable", "extra"]].each do |arguments|
      _stdout, stderr, status = run_cli("task", *arguments)
      assert_equal 2, status.exitstatus
      assert_includes stderr, "ACTIONを省略するか、register、unregister、enable（en）、disable（dis）"
      assert_includes stderr, "Usage: ruby bin/task"
    end
  end

  def test_failed_jobs_help_explains_history_options
    stdout, _stderr, status = run_cli("failed_jobs", "--help")
    assert status.success?
    assert_includes stdout, "--limit N"
    assert_includes stdout, "--offset N"
    assert_includes stdout, "--all"
    assert_includes stdout, "done最新と同時刻以降"
    assert_includes stdout, "自動retryは行いません"
  end

  def test_failed_jobs_rejects_invalid_paging_options
    [["--limit", "0"], ["--limit", "101"], ["--offset", "-1"]].each do |arguments|
      _stdout, stderr, status = run_cli("failed_jobs", *arguments)
      assert_equal 2, status.exitstatus
      assert_includes stderr, "Usage: ruby bin/failed_jobs"
    end
  end

  def test_cleanup_help_and_mode_requirement
    stdout, _stderr, status = run_cli("cleanup", "--help")
    assert status.success?
    assert_includes stdout, "--dry-run"
    assert_includes stdout, "--apply"
    assert_includes stdout, "--include-browser-cache"
    assert_includes stdout, "--days N"
    assert_includes stdout, "IndexedDBは保護"
    assert_includes stdout, "専用Chromeをすべて閉じ"

    _stdout, stderr, status = run_cli("cleanup")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "どちらか一方"

    _stdout, stderr, status = run_cli("cleanup", "--dry-run", "--apply")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "どちらか一方"

    _stdout, stderr, status = run_cli("cleanup", "--dry-run", "--include-browser-cache")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "--applyと一緒"
  end

  def test_dryrun_titles_help_explains_dictionary_check_without_posting
    stdout, _stderr, status = run_cli("dryrun_titles", "--help")
    assert status.success?
    assert_includes stdout, "title_rules.yml"
    assert_includes stdout, "各SNSへの投稿は行いません"
  end

  def test_threads_auth_help_explains_two_step_authentication
    stdout, _stderr, status = run_cli("threads_auth", "--help")
    assert status.success?
    assert_includes stdout, "--authorize"
    assert_includes stdout, "--callback"
    assert_includes stdout, "state/threads_token.json"
    assert_includes stdout, "Threadsへ投稿しません"
  end

  def test_browser_login_help_explains_isolated_profile
    stdout, _stderr, status = run_cli("browser_login", "--help")
    assert status.success?
    assert_includes stdout, "state/browser/"
    assert_includes stdout, "ruby bin/browser_login blogger"
    assert_includes stdout, "このコマンドは投稿を行いません"
  end

  def test_mixi2_smoke_help_promises_not_to_post
    stdout, _stderr, status = run_cli("mixi2_smoke", "--help")
    assert status.success?
    assert_includes stdout, "mixi2への投稿は行いません"
    assert_includes stdout, "ruby bin/browser_login mixi2"
  end

  def test_jotter_wallet_smoke_help_promises_read_only_wallet_check
    stdout, _stderr, status = run_cli("jotter_wallet_smoke", "--help")
    assert status.success?
    assert_includes stdout, "Browser IDとDEN残高"
    assert_includes stdout, "投稿、DEN検証要求、送金、振替は行わず"
    assert_includes stdout, "短いハッシュ"
  end

  def test_jotter_media_smoke_help_promises_not_to_post_or_pay
    stdout, _stderr, status = run_cli("jotter_media_smoke", "--help")
    assert status.success?
    assert_includes stdout, "画像1枚"
    assert_includes stdout, "投稿とDEN支払いは行いません"
    assert_includes stdout, "ruby bin/jotter_media_smoke photo.jpg"
  end

  def test_jotter_wallet_hold_help_explains_manual_transfer
    stdout, _stderr, status = run_cli("jotter_wallet_hold", "--help")
    assert status.success?
    assert_includes stdout, "手動DEN振替"
    assert_includes stdout, "Enterを押すまでChromeを保持"
    assert_includes stdout, "このコマンドは定期タスクの有効・無効を変更しません"
    assert_includes stdout, "定期タスクが有効なら、保持中もFedibirdの監視とJotter以外の投稿は続きます"
    assert_includes stdout, "常駐hold"
  end

  def test_jotter_wallet_verify_help_explains_verification_only
    stdout, _stderr, status = run_cli("jotter_wallet_verify", "--help")
    assert status.success?
    assert_includes stdout, "ID未表示でも確認済み専用プロファイル"
    assert_includes stdout, "--required DEN"
    assert_includes stdout, "送金・振替・投稿は行いません"
  end

  def test_help_is_compact_without_blank_lines_between_sections
    stdout, _stderr, status = run_cli("watch", "--help")
    assert status.success?
    refute_includes stdout, "\n\n"
  end

  def test_description_lines_use_the_same_two_space_indent_as_examples_and_notes
    stdout, _stderr, status = run_cli("watch", "--help")
    assert status.success?
    assert_includes stdout,
                    "\n  sns-multipostの入口としてFedibirdの新着を検出し、queue/に投稿ジョブを作成します。\n"
    assert_includes stdout,
                    "\n  通常はこの後に ruby bin/run_queue を実行して、各SNSへ投稿します。\n"
    assert_includes stdout, "\n  ruby bin/watch\n"
    assert_includes stdout, "\n  このコマンドだけでは各SNSへの投稿は実行しません。\n"
  end

  def test_post_uses_default_text_when_text_is_omitted
    assert_equal "おはようございます",
                 SnsMultipost::Cli.text_or_default([], default: "おはようございます")
    assert_equal "任意の 本文",
                 SnsMultipost::Cli.text_or_default([" 任意の", "本文 "], default: "おはようございます")
  end

  def test_post_help_describes_default_text
    stdout, _stderr, status = run_cli("post", "--help")
    assert status.success?
    assert_includes stdout, "Usage: ruby bin/post [options] [TEXT...]"
    assert_includes stdout, "--target SNS"
    assert_includes stdout, "--image PATH"
    assert_includes stdout, "--from-fedibird-latest"
    assert_includes stdout, "Fedibird、Bluesky、Tumblr、Blogger、mixi、mixi2"
    assert_includes stdout, "Threads、Blogger"
    assert_includes stdout, "API投稿は明示的な--targetによる予備・テスト経路"
    assert_includes stdout, "Bloggerは本文をAPI投稿"
    assert_includes stdout, "ruby bin/browser_login blogger"
    assert_includes stdout, "TEXTを省略した場合、本文は「おはようございます」になります。"
    assert_includes stdout, "ruby bin/post"
    assert_includes stdout, "別のwatch、post、run_queue、retryが実行中"
  end

  def test_post_latest_fedibird_rejects_text_and_local_image_before_loading_config
    _stdout, stderr, status = run_cli("post", "--from-fedibird-latest", "本文")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "TEXTを指定しません"

    _stdout, stderr, status = run_cli(
      "post", "--from-fedibird-latest", "--image", "photo.jpg")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "同時に指定できません"
  end

  def test_retry_requires_at_least_one_file
    _stdout, stderr, status = run_cli("retry")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "失敗ジョブのJSONファイルを指定してください"
    assert_includes stderr, "Usage: ruby bin/retry"
  end

  def test_retry_help_explains_unknown_delivery_resolution
    stdout, _stderr, status = run_cli("retry", "--help")
    assert status.success?
    assert_includes stdout, "--confirm-not-posted"
    assert_includes stdout, "--confirm-posted"
    assert_includes stdout, "再投稿せずdone/へ移して解決"
  end

  def test_retry_stops_unknown_delivery_before_loading_config
    Dir.mktmpdir do |dir|
      path = File.join(dir, "unknown.json")
      File.write(path, JSON.generate(
        "sns" => "jotter", "delivery_state" => "unknown"))

      _stdout, stderr, status = run_cli("retry", path)

      assert_equal 2, status.exitstatus
      assert_includes stderr, "投稿結果不明のため再試行を停止しました"
      assert_includes stderr, "--confirm-not-posted"
    end
  end

  def test_browser_login_requires_service
    _stdout, stderr, status = run_cli("browser_login")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "SNSを指定してください"
    assert_includes stderr, "Usage: ruby bin/browser_login"
  end

  def test_dryrun_titles_rejects_invalid_count
    %w[abc 0 -1].each do |count|
      _stdout, stderr, status = run_cli("dryrun_titles", count)
      assert_equal 2, status.exitstatus
      assert_includes stderr, "COUNTは1以上の整数"
    end
  end

  def test_commands_without_positional_arguments_reject_them_before_running
    %w[run_queue watch whoami].each do |command|
      _stdout, stderr, status = run_cli(command, "extra")
      assert_equal 2, status.exitstatus
      assert_includes stderr, "余分な引数"
      assert_includes stderr, "Usage: ruby bin/#{command}"
    end
  end
end
