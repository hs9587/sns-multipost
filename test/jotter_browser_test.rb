require_relative "test_helper"
require "jotter_browser"
require "rbconfig"

class JotterBrowserTest < Minitest::Test
  class TransientNodeNotFoundError < StandardError; end

  class FakeNode
    attr_reader :text

    def initialize(on_click: nil, on_type: nil, on_select_file: nil)
      @on_click = on_click
      @on_type = on_type
      @on_select_file = on_select_file
    end

    def click
      @on_click&.call
      self
    end

    def type(text)
      @text = text
      @on_type&.call(text)
      self
    end

    def select_file(path)
      @on_select_file&.call(path)
      self
    end
  end

  class FakeBrowser
    attr_reader :goto_count, :typed_text, :media_path, :quit_called, :screenshot_call,
                :confirm_clicks

    def initialize(wrong_account_once: false, confirm_post: true, hide_browser_id: false,
                    home_requires_reset: false, confirmation_steps: 1, post_detail: true,
                    stale_actions: [], savepoint_account_panel: false,
                    account_requires_home_reset: false,
                    account_open_requires_home_reset: false,
                    partial_home_session_after_account: false,
                    loading_home_once: false, wallet_zero_reads: 0,
                    composer_open_failures: 0, account_open_failures: 0,
                    network_tree_account_name: nil)
      @wrong_account_once = wrong_account_once
      @confirm_post = confirm_post
      @hide_browser_id = hide_browser_id
      @home_requires_reset = home_requires_reset
      @confirmation_steps = confirmation_steps
      @post_detail = post_detail
      @stale_actions = stale_actions.dup
      @savepoint_account_panel = savepoint_account_panel
      @account_requires_home_reset = account_requires_home_reset
      @account_open_requires_home_reset = account_open_requires_home_reset
      @partial_home_session_after_account = partial_home_session_after_account
      @loading_home_once = loading_home_once
      @wallet_zero_reads = wallet_zero_reads
      @composer_open_failures = composer_open_failures
      @account_open_failures = account_open_failures
      @network_tree_account_name = network_tree_account_name
      @home_reset = false
      @goto_count = 0
      @account_open = false
      @composer_open = false
      @submitted = false
      @confirm_clicks = 0
    end

    def goto(url)
      @goto_count += 1
      @url = url
      @account_open = false
      @composer_open = false
    end

    def evaluate(script, *_args)
      case script
      when SnsMultipost::JotterBrowser::WALLET_ROUTE_JS
        @url == SnsMultipost::JotterBrowser::WALLET_URL
      when SnsMultipost::JotterBrowser::LOGGED_IN_JS
        session_ready = (!@home_requires_reset &&
          !(@loading_home_once && !@home_reset)) || @home_reset
        partial = @partial_home_session_after_account && @account_was_opened
        { "loggedIn" => session_ready && !partial,
          "sessionReady" => session_ready,
          "home" => @url == SnsMultipost::JotterBrowser::HOME_URL || @home_reset }
      when SnsMultipost::JotterBrowser::HOME_RESET_JS
        @home_reset = true
      when SnsMultipost::JotterBrowser::SAVEPOINT_READY_JS
        if @loading_home_once && !@home_reset
          { "ready" => false, "sessionReady" => false, "loadingHome" => true,
            "hasWallet" => false, "hasUserFace" => false }
        elsif @savepoint_account_panel
          { "ready" => false, "sessionReady" => true, "hasWallet" => true,
            "hasUserFace" => false }
        else
          { "ready" => true, "sessionReady" => true }
        end
      when SnsMultipost::JotterBrowser::OPEN_ACCOUNT_JS
        return false if @account_open_requires_home_reset && !@home_reset
        if @account_open_failures.positive?
          @account_open_failures -= 1
          return false
        end
        @account_open = true
        @account_was_opened = true
      when SnsMultipost::JotterBrowser::ACCOUNT_NAME_JS
        return @network_tree_account_name if @network_tree_account_name
        return nil if @account_requires_home_reset && !@home_reset
        return nil unless @account_open || @savepoint_account_panel
        if @wrong_account_once && @goto_count < 2
          "temporary"
        else
          "hs9587"
        end
      when SnsMultipost::JotterBrowser::OPEN_COMPOSER_JS
        if @composer_open_failures.positive?
          @composer_open_failures -= 1
          return false
        end
        @composer_open = true
      when SnsMultipost::JotterBrowser::SET_PUBLIC_JS
        @composer_open
      when SnsMultipost::JotterBrowser::POST_URLS_JS
        []
      when SnsMultipost::JotterBrowser::POST_URL_JS
        @submitted && @confirmation_steps.zero? && @confirm_post ?
          "https://jotter.me/ja-JP/jot/#new" : nil
      when SnsMultipost::JotterBrowser::AT_POST_URL_JS
        @url == _args.first
      when SnsMultipost::JotterBrowser::POST_DETAIL_JS
        @post_detail && @url == "https://jotter.me/ja-JP/jot/#new" &&
          @typed_text.to_s.include?(_args.first.to_s)
      when SnsMultipost::JotterBrowser::WALLET_STATE_JS
        if @wallet_zero_reads.positive?
          @wallet_zero_reads -= 1
          return {
            "wallet" => true,
            "accountId" => "account-secret",
            "browserId" => @hide_browser_id ? nil : "browser-secret",
            "balances" => {
              "available" => "0", "unverified" => "0",
              "needsUpdate" => "0", "scheduled" => "0", "total" => "0"
            },
            "diagnostic" => []
          }
        end
        if @den_verified
          return {
            "wallet" => true,
            "accountId" => "account-secret",
            "browserId" => @hide_browser_id ? nil : "browser-secret",
            "balances" => {
              "available" => "270", "unverified" => "0",
              "needsUpdate" => "0", "scheduled" => "0", "total" => "270"
            },
            "diagnostic" => []
          }
        end
        {
          "wallet" => true,
          "accountId" => "account-secret",
          "browserId" => @hide_browser_id ? nil : "browser-secret",
          "balances" => {
            "available" => "180", "unverified" => "90",
            "needsUpdate" => "0", "scheduled" => "0", "total" => "270"
          },
          "diagnostic" => []
        }
      when SnsMultipost::JotterBrowser::VERIFY_UNVERIFIED_JS
        @den_verified = true
      when SnsMultipost::JotterBrowser::MEDIA_STATE_JS
        {
          "hasInput" => @composer_open,
          "inputCount" => @composer_open ? 1 : 0,
          "accept" => "image/jpeg,image/png",
          "multiple" => true,
          "fileCount" => @media_path ? 1 : 0,
          "previewCount" => @media_path ? 1 : 0,
          "requiredDen" => @media_path ? "90" : nil,
          "denLines" => @media_path ? ["90 DEN"] : [],
          "statusLines" => []
        }
      end
    end

    def at_xpath(selector)
      return unless selector == SnsMultipost::JotterBrowser::CONFIRM_XPATH &&
                    @submitted && @confirmation_steps.positive?

      FakeNode.new(on_click: -> {
        raise_stale_once(:confirm)
        @confirmation_steps -= 1
        @confirm_clicks += 1
      })
    end

    def at_css(selector)
      return nil unless @composer_open
      case selector
      when SnsMultipost::JotterBrowser::TEXT_SELECTOR
        FakeNode.new(
          on_click: -> { raise_stale_once(:editor) },
          on_type: ->(text) { @typed_text = text })
      when SnsMultipost::JotterBrowser::SUBMIT_SELECTOR
        FakeNode.new(on_click: -> { @submitted = true })
      when 'input[type="file"][accept*="image"]', SnsMultipost::JotterBrowser::MEDIA_SELECTOR
        FakeNode.new(on_select_file: ->(path) {
          raise_stale_once(:media)
          @media_path = path
        })
      end
    end

    def quit
      @quit_called = true
    end

    def screenshot(path:, full:)
      @screenshot_call = { path: path, full: full }
    end

    private

    def raise_stale_once(action)
      index = @stale_actions.index(action)
      return unless index

      @stale_actions.delete_at(index)
      raise TransientNodeNotFoundError, "stale #{action}"
    end
  end

  def client(browser, account_name: "hs9587", logger: nil)
    SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: account_name,
      browser: browser,
      timeout: 0,
      auth_timeout: 0,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      logger: logger,
      sleeper: ->(_seconds) {})
  end

  def test_composer_selector_supports_current_label_and_legacy_control
    script = SnsMultipost::JotterBrowser::OPEN_COMPOSER_JS

    assert_includes script, 'メモを作成します'
    assert_includes script, "aria-label"
    assert_includes script, "const legacy"
  end

  def test_chrome_startup_timeout_is_safe_deferred_retry
    browser = FakeBrowser.new
    jotter = client(browser)
    clock = [0, 31]

    error = assert_raises(SnsMultipost::DeferredRetryError) do
      jotter.send(:wait_for_debugger, 65_535, monotonic_clock: -> { clock.shift || 31 })
    end

    assert_equal "Jotter用Chromeの起動を確認できません（Chromeプロセスは起動中）", error.message
  end

  def test_chrome_startup_timeout_reports_early_process_exit
    browser = FakeBrowser.new
    jotter = client(browser)
    clock = [0, 31]

    error = assert_raises(SnsMultipost::DeferredRetryError) do
      jotter.send(
        :wait_for_debugger,
        65_535,
        monotonic_clock: -> { clock.shift || 31 },
        process_status_probe: -> { "終了コード7" })
    end

    assert_equal "Jotter用Chromeの起動を確認できません（終了コード7）", error.message
  end

  def test_smoke_restarts_owned_chrome_after_startup_timeout
    browser = FakeBrowser.new
    messages = []
    launches = 0
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      timeout: 0,
      auth_timeout: 0,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      logger: ->(message) { messages << message },
      sleeper: ->(_seconds) {})
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches += 1
      if launches == 1
        raise SnsMultipost::DeferredRetryError, "Jotter用Chromeの起動を確認できません"
      end

      instance_variable_set(:@browser, browser)
    end

    result = jotter.smoke

    assert_equal 2, launches
    assert_equal true, result["hasEditor"]
    assert_includes messages, "Jotter: 専用Chromeの起動を確認できないため再起動"
    assert_includes messages, "Jotter: セーブポイント復元を試行 2/4"
  end

  def test_single_savepoint_attempt_does_not_open_more_tabs_after_startup_failure
    launches = 0
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      savepoint_attempts: 1,
      logger: ->(_message) {},
      sleeper: ->(_seconds) {})
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches += 1
      raise SnsMultipost::DeferredRetryError, "Jotter用Chromeの起動を確認できません"
    end

    assert_raises(SnsMultipost::DeferredRetryError) { jotter.smoke }
    assert_equal 1, launches
  end

  def test_early_chrome_exit_does_not_retry_and_add_more_tabs
    launches = 0
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      logger: ->(_message) {},
      sleeper: ->(_seconds) {})
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches += 1
      raise SnsMultipost::DeferredRetryError,
            "Jotter用Chromeの起動を確認できません（終了コード0）"
    end

    assert_raises(SnsMultipost::DeferredRetryError) { jotter.smoke }
    assert_equal 1, launches
  end

  def test_stops_only_detected_orphaned_jotter_profile_before_launch
    scans = [[12_345], []]
    killed = []
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      profile_process_finder: ->(_path) { scans.shift || [] },
      process_tree_killer: ->(pid) { killed << pid; true },
      logger: ->(message) { messages << message },
      sleeper: ->(_seconds) {})

    jotter.send(:stop_orphaned_profile_chrome)

    assert_equal [12_345], killed
    assert_includes messages, "Jotter: 残っている専用Chromeを1件停止"
  end

  def test_smoke_retries_until_expected_account_and_opens_public_composer
    browser = FakeBrowser.new(wrong_account_once: true)
    result = client(browser).smoke

    assert_operator browser.goto_count, :>=, 3
    assert_equal true, result["hasEditor"]
    assert_equal true, result["hasSubmit"]
    assert_equal true, result["hasPublic"]
  end

  def test_smoke_waits_for_account_button_while_home_ui_is_redrawing
    browser = FakeBrowser.new(account_open_failures: 3)
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      browser: browser,
      timeout: 0,
      auth_timeout: 1,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      sleeper: ->(_seconds) {},
      logger: ->(message) { messages << message })

    result = jotter.smoke

    assert_equal true, result["hasEditor"]
    assert_includes messages, "Jotter: アカウント設定の表示を待機"
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
    refute_includes messages, "Jotter: アカウント設定を開けません"
  end

  def test_smoke_reloads_home_when_account_button_remains_unavailable
    browser = FakeBrowser.new(account_open_requires_home_reset: true)
    messages = []
    jotter = client(browser, logger: ->(message) { messages << message })

    result = jotter.smoke

    assert_equal true, result["hasEditor"]
    assert_includes messages, "Jotter: アカウントUI未表示のためホームを再読込"
    assert_includes messages, "Jotter: ホーム再読込後にアカウントを再確認"
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
  end

  def test_smoke_accepts_expected_account_from_network_tree
    browser = FakeBrowser.new(
      savepoint_account_panel: true,
      network_tree_account_name: "hs9587")
    messages = []

    result = client(browser, logger: ->(message) { messages << message }).smoke

    assert_equal true, result["hasEditor"]
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
    refute_includes messages, "Jotter: アカウント設定の表示を待機"
  end

  def test_account_name_script_reads_current_network_tree_user
    script = SnsMultipost::JotterBrowser::ACCOUNT_NAME_JS

    assert_includes script, "\\(You\\)"
    assert_includes script, "match[1].trim()"
  end

  def test_smoke_reloads_home_when_account_panel_remains_open
    browser = FakeBrowser.new(home_requires_reset: true)

    result = client(browser).smoke

    assert_equal true, result["hasEditor"]
    assert_equal true, result["hasSubmit"]
  end

  def test_smoke_recovers_when_savepoint_opens_authenticated_account_panel
    browser = FakeBrowser.new(
      savepoint_account_panel: true,
      home_requires_reset: true,
      account_requires_home_reset: true)
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      browser: browser,
      timeout: 0,
      auth_timeout: 0,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      sleeper: ->(_seconds) {},
      logger: ->(message) { messages << message })

    result = jotter.smoke

    assert_equal true, result["hasEditor"]
    assert_includes messages, "Jotter: ログイン済みの別画面を確認（ホーム復帰を試行）"
    assert_includes messages, "Jotter: ログイン済み画面からホームを再表示"
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
  end

  def test_smoke_accepts_verified_session_while_home_login_ui_is_redrawing
    browser = FakeBrowser.new(partial_home_session_after_account: true)
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      browser: browser,
      timeout: 0,
      auth_timeout: 0,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      sleeper: ->(_seconds) {},
      logger: ->(message) { messages << message })

    result = jotter.smoke

    assert result["hasEditor"]
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
    assert_includes messages, "Jotter: ログインUIは一部読込中ですがセッションを確認"
  end

  def test_smoke_recovers_authenticated_home_stuck_loading
    browser = FakeBrowser.new(loading_home_once: true)
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      account_name: "hs9587",
      browser: browser,
      timeout: 0,
      auth_timeout: 0,
      confirmation_timeout: 0,
      wallet_browser_id_timeout: 0,
      savepoint_settle_seconds: 0,
      sleeper: ->(_seconds) {},
      logger: ->(message) { messages << message })

    result = jotter.smoke

    assert result["hasEditor"]
    assert_includes messages, "Jotter: ログイン済みホームが読み込み中のため再読込"
    assert_includes messages, "Jotter: 読み込み中のホームを再表示"
  end

  def test_post_enters_text_selects_public_and_confirms_url
    browser = FakeBrowser.new
    result = client(browser).post(text: "Jotterテスト")

    assert_equal "Jotterテスト", browser.typed_text
    assert_equal 1, browser.confirm_clicks
    assert_equal true, result[:posted]
    assert_equal "https://jotter.me/ja-JP/jot/#new", result[:url]
  end

  def test_post_reloads_home_and_retries_when_composer_does_not_open
    browser = FakeBrowser.new(composer_open_failures: 1)
    messages = []

    result = client(browser, logger: ->(message) { messages << message }).post(
      text: "投稿フォーム回復テスト")

    assert result[:posted]
    assert_equal "投稿フォーム回復テスト", browser.typed_text
    assert_includes messages, "Jotter: 投稿フォームを開けないためホームを再読込"
    assert_includes messages, "Jotter: 投稿前のセッションを再確認"
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
    assert_includes messages, "Jotter: 投稿フォームを再試行"
    assert_includes messages, "Jotter: ホーム再読込後に投稿フォームを確認"
  end

  def test_post_accepts_consecutive_confirmation_steps
    browser = FakeBrowser.new(confirmation_steps: 2)

    result = client(browser).post(text: "二段階確認")

    assert_equal 2, browser.confirm_clicks
    assert result[:posted]
  end

  def test_image_post_reacquires_nodes_replaced_before_submit
    Dir.mktmpdir do |dir|
      path = File.join(dir, "one.png")
      File.binwrite(path, "one")
      browser = FakeBrowser.new(stale_actions: %i[editor media confirm])
      expected = Digest::SHA256.hexdigest("jotter-wallet-v1\0browser-secret")[0, 12]

      result = client(browser).post(
        text: "再取得テスト", media_paths: [path],
        expected_browser_id_fingerprint: expected)

      assert_equal "再取得テスト", browser.typed_text
      assert_equal path, browser.media_path
      assert result[:posted]
    end
  end

  def test_post_requires_text_on_individual_post_page
    browser = FakeBrowser.new(post_detail: false)

    error = assert_raises(SnsMultipost::DeliveryUnknownError) do
      client(browser).post(text: "個別画面確認")
    end

    assert_match(/個別画面を確認できません/, error.message)
  end

  def test_post_detail_requires_a_recent_publication_time
    script = SnsMultipost::JotterBrowser::POST_DETAIL_JS

    assert_includes script, "time[datetime]"
    assert_includes script, "年(\\d{1,2})月"
    assert_includes script, "timestamp >= notBefore"
  end

  def test_post_url_requires_a_recent_publication_time_before_opening_candidate
    script = SnsMultipost::JotterBrowser::POST_URL_JS

    assert_includes script, "time[datetime]"
    assert_includes script, "timestamp >= notBefore"
    assert_includes script, "unique.length === 1"
  end

  def test_existing_urls_include_current_individual_post
    script = SnsMultipost::JotterBrowser::POST_URLS_JS

    assert_includes script, "urls.push(location.href)"
    assert_includes script, "new Set(urls)"
  end

  def test_individual_post_check_accepts_doc_and_hash_routes
    script = SnsMultipost::JotterBrowser::POST_DETAIL_JS

    assert_includes script, "location.pathname.includes('/jot/')"
    assert_includes script, "location.pathname.includes('/doc/')"
    assert_includes script, "!!location.hash"
  end

  def test_wallet_smoke_reads_ids_and_den_without_posting
    browser = FakeBrowser.new
    result = client(browser).wallet_smoke

    assert_equal "account-secret", result["accountId"]
    assert_equal "browser-secret", result["browserId"]
    assert_equal "180", result.dig("balances", "available")
    assert_equal 0, browser.confirm_clicks
  end

  def test_wallet_state_supports_wide_grid_with_labels_before_values
    script = SnsMultipost::JotterBrowser::WALLET_STATE_JS

    assert_includes script, "groupedBalances"
    assert_includes script, "labels form one compact grid row"
    assert_includes script, "balanceValue('unverified')"
    assert_includes script, "balanceValue('needsUpdate')"
  end

  def test_wallet_hold_keeps_browser_open_during_block
    browser = FakeBrowser.new
    yielded = nil
    result = client(browser).wallet_hold do |state|
      yielded = state
      refute browser.quit_called
    end

    assert_equal "browser-secret", yielded["browserId"]
    assert_equal "180", result.dig("balances", "available")
    assert_nil browser.quit_called
  end

  def test_managed_hold_recovers_on_the_same_tab_without_relaunching_chrome
    browser = FakeBrowser.new
    messages = []
    jotter = client(browser, logger: ->(message) { messages << message })
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) { flunk "unexpected relaunch" }
    jotter.wallet_hold do
      browser.goto("https://www.google.com/")
      jotter.maintain_wallet_hold(check_interval: 1) do
        browser.evaluate(SnsMultipost::JotterBrowser::WALLET_ROUTE_JS)
      end
    end

    assert_includes messages, "Jotter常駐hold: ウォレットを同じタブで開き直します"
    assert_includes messages, "Jotter常駐hold: ウォレットへ復帰しました"
    assert_equal 0, browser.confirm_clicks
  end

  def test_disconnected_hold_attempts_one_guarded_restart_and_propagates_failure
    jotter = client(FakeBrowser.new)
    jotter.define_singleton_method(:wallet_hold_route) { nil }
    attempts = []
    jotter.define_singleton_method(:open_wallet_state) do |**options|
      attempts << options
      raise "restart failed"
    end

    error = assert_raises(RuntimeError) do
      jotter.maintain_wallet_hold(check_interval: 1) { false }
    end
    assert_equal "restart failed", error.message
    assert_equal [{ require_browser_id: false, reuse_tab: false, retry_in_same_tab: true }], attempts
  end

  def test_disconnected_hold_skips_close_command_and_bounds_stalled_quit
    messages = []
    steps = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      shutdown_timeout: 0.1, logger: ->(message) { messages << message },
      sleeper: ->(_seconds) {})
    stale_browser = Object.new
    stale_browser.define_singleton_method(:close) { steps << :unexpected_close }
    stale_browser.define_singleton_method(:quit) { steps << :quit; sleep 10 }
    jotter.instance_variable_set(:@browser, stale_browser)
    jotter.instance_variable_set(:@page, Object.new)
    jotter.instance_variable_set(:@chrome_pid, 123)
    jotter.define_singleton_method(:wallet_hold_route) { nil }
    jotter.define_singleton_method(:reap_chrome_process) { steps << :reap }
    jotter.define_singleton_method(:open_wallet_state) do |**options|
      steps << [:restart, options.fetch(:retry_in_same_tab)]
      raise "stop test"
    end

    assert_raises(RuntimeError) { jotter.maintain_wallet_hold(check_interval: 1) { false } }
    assert_equal [:quit, :reap, [:restart, true]], steps
    assert_nil jotter.instance_variable_get(:@page)
    assert_nil jotter.instance_variable_get(:@browser)
    assert messages.any? { |message| message.include?("Chrome接続の終了がタイムアウト") }
  end

  def test_hold_recovery_retries_missing_account_ui_in_the_launched_tab
    launches = 0
    browser = FakeBrowser.new(account_open_failures: 2)
    messages = []
    jotter = client(browser, logger: ->(message) { messages << message })
    jotter.instance_variable_set(:@owns_browser, true)
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches += 1
      instance_variable_set(:@browser, browser)
      browser.goto("https://secret.example/savepoint")
    end

    state = jotter.send(:open_wallet_state, require_browser_id: false, retry_in_same_tab: true)

    assert_equal 1, launches
    assert_equal "account-secret", state["accountId"]
    assert_includes messages, "Jotter: アカウント表示名を確認できません"
    assert_includes messages, "Jotter常駐hold: 同じタブでセーブポイント復元と本人確認を再試行"
    assert_includes messages, "Jotter: 期待するアカウント表示名と一致"
  end

  def test_posts_retry_missing_account_ui_without_relaunching_chrome
    Dir.mktmpdir do |dir|
      path = File.join(dir, "photo.jpg")
      File.write(path, "fake image")
      [[], [path]].each do |images|
        browser = FakeBrowser.new(account_open_failures: 2)
        messages = []
        jotter, launches = owned_post_client(browser, messages)

        result = jotter.post(
          text: "本人確認の再試行", media_paths: images,
          expected_browser_id_fingerprint: Digest::SHA256.hexdigest("jotter-wallet-v1\0browser-secret")[0, 12])

        assert_equal true, result[:posted]
        assert_equal 1, launches.length
        assert_equal 1, browser.confirm_clicks
        assert_includes messages, "Jotter: 同じタブでセーブポイント復元と本人確認を再試行"
      end
    end
  end

  def test_post_account_mismatch_exhausts_existing_attempts_without_sending
    browser = FakeBrowser.new(network_tree_account_name: "another-account")
    messages = []
    jotter, launches = owned_post_client(browser, messages)

    assert_raises(SnsMultipost::DeferredRetryError) { jotter.post(text: "送らない") }
    assert_equal 1, launches.length
    assert_equal 3, messages.count("Jotter: 同じタブでセーブポイント復元と本人確認を再試行")
    assert_nil browser.typed_text
    assert_equal 0, browser.confirm_clicks
  end

  def owned_post_client(browser, messages)
    launches = []
    jotter = client(browser, logger: ->(message) { messages << message })
    jotter.instance_variable_set(:@owns_browser, true)
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches << true
      instance_variable_set(:@browser, browser)
      browser.goto("https://secret.example/savepoint")
    end
    [jotter, launches]
  end

  def test_hold_recovery_does_not_open_wallet_when_account_does_not_match
    browser = FakeBrowser.new(network_tree_account_name: "another-account")
    jotter = client(browser)

    assert_raises(SnsMultipost::DeferredRetryError) do
      jotter.send(:open_wallet_state, require_browser_id: false, retry_in_same_tab: true)
    end
    refute browser.evaluate(SnsMultipost::JotterBrowser::WALLET_ROUTE_JS)
  end

  def test_hold_recovery_does_not_launch_again_if_chrome_never_connects
    launches = 0
    jotter = SnsMultipost::JotterBrowser.new(savepoint_url: "https://secret.example/savepoint")
    jotter.define_singleton_method(:launch_uncontrolled_savepoint) do
      launches += 1
      raise SnsMultipost::DeferredRetryError, "startup failed"
    end

    assert_raises(SnsMultipost::DeferredRetryError) do
      jotter.send(:open_wallet_state, retry_in_same_tab: true)
    end
    assert_equal 1, launches
  end

  def test_account_name_appearing_during_button_wait_is_used
    browser = FakeBrowser.new
    probes = 0
    browser.define_singleton_method(:evaluate) do |script, *args|
      if script == SnsMultipost::JotterBrowser::ACCOUNT_NAME_JS
        probes += 1
        probes == 1 ? nil : "hs9587"
      elsif script == SnsMultipost::JotterBrowser::OPEN_ACCOUNT_JS
        raise "button must not be needed"
      else
        super(script, *args)
      end
    end

    assert_equal "hs9587", client(browser).send(:read_account_name)
  end

  def test_wallet_verify_checks_identity_then_makes_den_available
    browser = FakeBrowser.new
    identity = nil
    result = client(browser).wallet_verify(
      required_den: 200, attempts: 2, verification_timeout: 0) do |state|
      identity = state["browserId"]
    end

    assert_equal "browser-secret", identity
    assert_equal "available", result["status"]
    assert_equal 1, result["attempts"]
    assert_equal "270", result.dig("after", "balances", "available")
  end

  def test_wallet_verify_continues_with_saved_profile_when_browser_id_is_hidden
    browser = FakeBrowser.new(hide_browser_id: true)
    expected = Digest::SHA256.hexdigest("jotter-wallet-v1\0browser-secret")[0, 12]

    result = client(browser).wallet_verify(
      required_den: 90, expected_browser_id_fingerprint: expected)

    assert_equal "already_available", result["status"]
  end

  def test_wallet_verify_reloads_transient_all_zero_balances
    browser = FakeBrowser.new(wallet_zero_reads: 2)
    messages = []

    result = client(browser, logger: ->(message) { messages << message }).wallet_verify(
      required_den: 90)

    assert_equal "already_available", result["status"]
    assert_includes messages, "Jotter: ウォレット残高が全項目0のため再読込 1/3"
    refute_includes messages, "Jotter: 再読込後もウォレット残高が全項目0"
  end

  def test_wallet_verify_preserves_shortage_after_all_zero_reload_attempts
    browser = FakeBrowser.new(wallet_zero_reads: 10)
    messages = []

    error = assert_raises(RuntimeError) do
      client(browser, logger: ->(message) { messages << message }).wallet_verify(
        required_den: 90)
    end

    assert_match(/合計0/, error.message)
    assert_includes messages, "Jotter: ウォレット残高が全項目0のため再読込 3/3"
    assert_includes messages, "Jotter: 再読込後もウォレット残高が全項目0"
  end

  def test_wallet_verify_rejects_visible_mismatched_browser_id
    error = assert_raises(RuntimeError) do
      client(FakeBrowser.new).wallet_verify(
        required_den: 90, expected_browser_id_fingerprint: "saved-reference")
    end

    assert_match(/保存済み基準と一致しません/, error.message)
  end

  def test_den_shortage_recommends_waiting_when_needs_update_can_cover_cost
    state = {
      "balances" => {
        "available" => "10", "unverified" => "0", "needsUpdate" => "8,835",
        "scheduled" => "0", "total" => "8,845"
      }
    }

    error = assert_raises(RuntimeError) do
      client(FakeBrowser.new).send(:verify_wallet_den, state, required_den: 90)
    end

    assert_match(/要更新8835/, error.message)
    assert_match(/jotter_wallet_hold/, error.message)
    assert_match(/開いて待つ/, error.message)
  end

  def test_den_shortage_recommends_transfer_when_total_is_insufficient
    state = {
      "balances" => {
        "available" => "10", "unverified" => "0", "needsUpdate" => "0",
        "scheduled" => "0", "total" => "10"
      }
    }

    error = assert_raises(RuntimeError) do
      client(FakeBrowser.new).send(:verify_wallet_den, state, required_den: 90)
    end

    assert_match(/合計10/, error.message)
    assert_match(/振り替えてください/, error.message)
  end

  def test_media_smoke_selects_one_image_without_posting
    Dir.mktmpdir do |dir|
      path = File.join(dir, "one.png")
      File.binwrite(path, "image")
      browser = FakeBrowser.new
      result = client(browser).media_smoke(path)

      assert_equal 1, result["fileCount"]
      assert_equal 1, result["previewCount"]
      assert_equal "90", result["requiredDen"]
      assert_equal ["90 DEN"], result["denLines"]
      assert_equal 0, browser.confirm_clicks
    end
  end

  def test_post_attaches_first_image_after_wallet_identity_and_den_check
    Dir.mktmpdir do |dir|
      first = File.join(dir, "one.png")
      second = File.join(dir, "two.png")
      File.binwrite(first, "one")
      File.binwrite(second, "two")
      browser = FakeBrowser.new
      expected = Digest::SHA256.hexdigest("jotter-wallet-v1\0browser-secret")[0, 12]

      result = client(browser).post(
        text: "画像投稿", media_paths: [first, second],
        expected_browser_id_fingerprint: expected)

      assert_equal first, browser.media_path
      assert_equal true, result[:posted]
    end
  end

  def test_image_post_can_use_confirmed_profile_when_browser_id_is_not_visible
    Dir.mktmpdir do |dir|
      path = File.join(dir, "one.png")
      File.binwrite(path, "one")
      browser = FakeBrowser.new(hide_browser_id: true)

      result = client(browser).post(
        text: "無人画像投稿", media_paths: [path],
        expected_browser_id_fingerprint: "saved-reference")

      assert_equal path, browser.media_path
      assert result[:posted]
    end
  end

  def test_rejects_missing_savepoint
    error = assert_raises(RuntimeError) do
      SnsMultipost::JotterBrowser.new(savepoint_url: "")
    end
    assert_match(/savepoint_url/, error.message)
  end

  def test_failure_captures_screenshot
    Dir.mktmpdir do |dir|
      browser = FakeBrowser.new(confirm_post: false)
      path = File.join(dir, "failed", "job.png")
      assert_raises(SnsMultipost::DeliveryUnknownError) do
        client(browser).post(text: "失敗", failure_screenshot_path: path)
      end
      assert_equal({ path: path, full: false }, browser.screenshot_call)
    end
  end

  def test_reap_chrome_process_kills_process_tree_after_shutdown_timeout
    pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30")
    killed = []
    messages = []
    jotter = SnsMultipost::JotterBrowser.new(
      savepoint_url: "https://secret.example/savepoint",
      browser: FakeBrowser.new,
      shutdown_timeout: 0,
      process_tree_killer: ->(target_pid) {
        killed << target_pid
        Process.kill("KILL", target_pid)
        true
      },
      logger: ->(message) { messages << message },
      sleeper: ->(_seconds) { Thread.pass })
    jotter.instance_variable_set(:@chrome_pid, pid)

    jotter.send(:reap_chrome_process)

    assert_equal [pid], killed
    assert_nil jotter.instance_variable_get(:@chrome_pid)
    assert_includes messages, "Jotter: 専用Chromeが終了しないためプロセスツリーを停止"
  ensure
    begin
      Process.kill("KILL", pid) if pid
    rescue Errno::ESRCH, Errno::EINVAL
      nil
    end
    begin
      Process.waitpid(pid) if pid
    rescue Errno::ECHILD
      nil
    end
  end
end
