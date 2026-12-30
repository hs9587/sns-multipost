require "fileutils"
require_relative "delivery_error"
require "digest"
require "net/http"
require "socket"
require "time"
require "timeout"
require "uri"
require_relative "browser_profile"
require_relative "task_status"

module SnsMultipost
  class JotterBrowser
    HOME_URL = "https://jotter.me/ja-JP/".freeze
    WALLET_URL = "https://jotter.me/ja-JP/wallet/".freeze
    WALLET_ROUTE_JS = "location.origin === 'https://jotter.me' && location.pathname === '/ja-JP/wallet/'".freeze
    TEXT_SELECTOR = 'textarea[name="text"]'.freeze
    MEDIA_SELECTOR = 'input[type="file"]'.freeze
    SUBMIT_SELECTOR = 'button[type="submit"]'.freeze
    CONFIRM_XPATH = "//button[normalize-space()='Ok' or normalize-space()='OK']".freeze
    MAX_POST_CONFIRMATIONS = 4
    NODE_ACTION_ATTEMPTS = 3
    WALLET_ZERO_BALANCE_RELOAD_ATTEMPTS = 3
    WALLET_RELOAD_SETTLE_SECONDS = 3
    WALLET_BALANCE_KEYS = %w[available unverified needsUpdate scheduled total].freeze
    SAVEPOINT_ATTEMPTS = 4
    SAVEPOINT_SETTLE_SECONDS = 30
    AUTH_TIMEOUT = 40
    CHROME_STARTUP_TIMEOUT = 30

    LOGGED_IN_JS = <<~'JS'.freeze
      (() => {
        const welcome = location.pathname.includes('/welcome');
        const hasWallet = !!document.querySelector('a[href="/ja-JP/wallet/"]');
        const hasUserFace = !!document.querySelector('input[type="image"].user-face');
        return {
          loggedIn: !welcome && hasWallet && hasUserFace,
          sessionReady: !welcome && hasWallet,
          home: location.pathname === '/ja-JP/' && !location.hash
        };
      })()
    JS

    HOME_RESET_JS = <<~'JS'.freeze
      (() => {
        history.replaceState(null, '', '/ja-JP/');
        location.reload();
        return true;
      })()
    JS

    SAVEPOINT_READY_JS = <<~'JS'.freeze
      (() => {
        const welcome = location.pathname.includes('/welcome');
        const hashPresent = location.hash !== '';
        const hasWallet = !!document.querySelector('a[href="/ja-JP/wallet/"]');
        const hasUserFace = !!document.querySelector('input[type="image"].user-face');
        const bodyText = document.body?.innerText || '';
        const loadingHome = !welcome && location.pathname === '/ja-JP/' &&
          /(?:読み込み中|loading)/i.test(bodyText) &&
          /[\(（]\s*You\s*[\)）]/i.test(bodyText);
        return {
          ready: !welcome && hasWallet && hasUserFace,
          sessionReady: !welcome && hasWallet,
          loadingHome: loadingHome,
          welcome: welcome,
          hashPresent: hashPresent,
          hasWallet: hasWallet,
          hasUserFace: hasUserFace,
          documentReady: document.readyState
        };
      })()
    JS

    OPEN_ACCOUNT_JS = <<~'JS'.freeze
      (() => {
        const el = Array.from(document.querySelectorAll('input[type="image"].user-face'))
          .find((node) => node.offsetWidth || node.offsetHeight);
        if (!el) return false;
        el.click();
        return true;
      })()
    JS

    ACCOUNT_NAME_JS = <<~'JS'.freeze
      (() => {
        const inputs = Array.from(document.querySelectorAll('input'))
          .filter((node) => (node.offsetWidth || node.offsetHeight) &&
            !['button', 'image', 'file', 'submit', 'search'].includes(node.type));
        const named = inputs.find((node) => node.labels &&
          Array.from(node.labels).some((label) => label.textContent.trim() === 'Name'));
        const candidate = named || inputs.find((node) => node.placeholder && !node.closest('nav'));
        if (candidate) return candidate.value;

        const lines = (document.body?.innerText || '')
          .split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
        const current = lines.find((line) => /\(You\)\s*$/.test(line));
        const match = current && current.match(/^(.+?)\s+@\S+.*\(You\)\s*$/);
        return match ? match[1].trim() : null;
      })()
    JS

    OPEN_COMPOSER_JS = <<~'JS'.freeze
      (() => {
        if (document.querySelector('textarea[name="text"]')) return true;

        const visible = (node) => node.offsetWidth || node.offsetHeight;
        const labels = (node) => [
          node.getAttribute('title'),
          node.getAttribute('aria-label'),
          node.getAttribute('value'),
          node.getAttribute('alt'),
          node.getAttribute('name'),
          node.getAttribute('data-name'),
          node.getAttribute('data-action'),
          node.textContent
        ].filter(Boolean).map((value) => value.trim().toLowerCase()).filter(Boolean);
        const exactLabels = ['post', 'compose', 'write', '投稿'];
        const phraseLabels = [
          'メモを投稿', 'メモを作成します',
          'create a jot', 'post a jot', 'write a jot'
        ];
        const controls = Array.from(document.querySelectorAll(
          'nav input[type="button"], nav input[type="image"], nav button, nav a, nav [role="button"]'
        )).filter(visible);
        const labelled = controls.find((node) => {
          const values = labels(node);
          return values.some((value) => exactLabels.includes(value) ||
            phraseLabels.some((candidate) => value.includes(candidate)));
        });
        const legacy = controls.find((node) =>
          node.matches('input[type="button"]') && labels(node).length === 0);
        const el = labelled || legacy;
        if (!el) return false;
        el.click();
        return true;
      })()
    JS

    SET_PUBLIC_JS = <<~'JS'.freeze
      (() => {
        const select = document.querySelector('select');
        if (!select || !Array.from(select.options).some((option) => option.value === 'auth')) return false;
        select.value = 'auth';
        select.dispatchEvent(new Event('input', { bubbles: true }));
        select.dispatchEvent(new Event('change', { bubbles: true }));
        return select.value === 'auth';
      })()
    JS

    POST_URLS_JS = <<~'JS'.freeze
      (() => {
        const urls = Array.from(document.querySelectorAll('a[href*="/ja-JP/jot/#"]'))
          .map((link) => new URL(link.getAttribute('href'), location.origin).href);
        if (location.pathname.includes('/jot/') && location.hash) urls.push(location.href);
        return Array.from(new Set(urls));
      })()
    JS

    POST_URL_JS = <<~'JS'.freeze
      (() => {
        const normalize = (value) => (value || '').replace(/\s+/g, ' ').trim();
        const expected = normalize(arguments[0]);
        const excluded = new Set(arguments[1] || []);
        const notBefore = Date.parse(arguments[2] || '');
        const timestamps = (root) => {
          const values = Array.from(root.querySelectorAll('time[datetime]'))
            .map((node) => Date.parse(node.getAttribute('datetime')))
            .filter(Number.isFinite);
          const text = root.innerText || root.textContent || '';
          for (const match of text.matchAll(
            /(\d{4})年(\d{1,2})月(\d{1,2})日(?:\([^)]*\))?\s*(\d{1,2}):(\d{2})(?::(\d{2}))?/g
          )) {
            values.push(new Date(
              Number(match[1]), Number(match[2]) - 1, Number(match[3]),
              Number(match[4]), Number(match[5]), Number(match[6] || 0)
            ).getTime());
          }
          return values;
        };
        const recent = (root) => Number.isFinite(notBefore) &&
          timestamps(root).some((timestamp) => timestamp >= notBefore);
        const bodyText = normalize(document.body?.innerText);
        if (location.pathname.includes('/jot/') && location.hash &&
            !excluded.has(location.href) && bodyText.includes(expected) && recent(document.body)) {
          return location.href;
        }
        const paragraphs = Array.from(document.querySelectorAll('p'))
          .filter((body) => normalize(body.textContent).includes(expected));
        for (const body of paragraphs) {
          let scope = body;
          for (let i = 0; i < 5 && scope; i += 1, scope = scope.parentElement) {
            const links = scope.querySelectorAll && scope.querySelectorAll('a[href*="/ja-JP/jot/#"]');
            const urls = Array.from(links || [])
              .map((link) => new URL(link.getAttribute('href'), location.origin).href)
              .filter((url) => !excluded.has(url));
            const unique = Array.from(new Set(urls));
            if (unique.length === 1 && recent(scope)) return unique[0];
          }
        }
        return null;
      })()
    JS

    AT_POST_URL_JS = <<~'JS'.freeze
      (() => location.href === arguments[0])()
    JS

    POST_DETAIL_JS = <<~'JS'.freeze
      (() => {
        const normalize = (value) => (value || '').replace(/\s+/g, ' ').trim();
        const expected = normalize(arguments[0]);
        const notBefore = Date.parse(arguments[1] || '');
        const bodyText = document.body?.innerText || '';
        const individual = location.pathname.includes('/jot/') ||
          location.pathname.includes('/doc/') || !!location.hash;
        const timestamps = Array.from(document.querySelectorAll('time[datetime]'))
          .map((node) => Date.parse(node.getAttribute('datetime')))
          .filter(Number.isFinite);
        for (const match of bodyText.matchAll(
          /(\d{4})年(\d{1,2})月(\d{1,2})日(?:\([^)]*\))?\s*(\d{1,2}):(\d{2})(?::(\d{2}))?/g
        )) {
          timestamps.push(new Date(
            Number(match[1]), Number(match[2]) - 1, Number(match[3]),
            Number(match[4]), Number(match[5]), Number(match[6] || 0)
          ).getTime());
        }
        const recent = Number.isFinite(notBefore) &&
          timestamps.some((timestamp) => timestamp >= notBefore);
        return individual &&
          normalize(bodyText).includes(expected) && recent;
      })()
    JS

    WALLET_STATE_JS = <<~'JS'.freeze
      (() => {
        const normalize = (value) => (value || '').replace(/\s+/g, ' ').trim();
        const lines = (document.body?.innerText || '')
          .split(/\r?\n/).map(normalize).filter(Boolean);
        const definitions = {
          accountId: ['口座ID', '口座 ID', 'Account ID'],
          browserId: ['Browser ID', 'ブラウザID', 'ブラウザ ID'],
          available: ['利用可能', 'Available'],
          unverified: ['未検証', 'Unverified'],
          needsUpdate: ['要更新', 'Needs update', 'Update required'],
          scheduled: ['入金予定', 'Scheduled income', 'Scheduled deposit'],
          total: ['合計', 'Total']
        };
        const allLabels = Object.values(definitions).flat();
        const isLabel = (line) => allLabels.some((label) => line === label);
        const valueAfter = (labels) => {
          for (let index = 0; index < lines.length; index += 1) {
            const line = lines[index];
            const label = labels.find((candidate) =>
              line === candidate || line.startsWith(`${candidate}:`) ||
              line.startsWith(`${candidate}：`) || line.startsWith(`${candidate} `));
            if (!label) continue;
            const inline = normalize(line.slice(label.length).replace(/^\s*[:：]\s*/, ''));
            if (inline) return inline;
            for (let offset = 1; offset <= 3; offset += 1) {
              const candidate = lines[index + offset];
              if (!candidate || isLabel(candidate)) continue;
              return candidate;
            }
          }
          return null;
        };
        const numberFrom = (value) => {
          const match = normalize(value).match(/-?[0-9][0-9,.]*/);
          return match ? match[0] : null;
        };
        // Wide wallet layouts render the five labels first and their five
        // values on the following visual row.  In that layout valueAfter()
        // can mistake the first zero for several different balances.
        const balanceDefinitions = {
          available: definitions.available,
          unverified: definitions.unverified,
          needsUpdate: definitions.needsUpdate,
          scheduled: definitions.scheduled,
          total: definitions.total
        };
        const groupedBalances = (() => {
          const labels = Object.entries(balanceDefinitions).map(([key, names]) => ({
            key,
            index: lines.findIndex((line) => names.includes(line))
          }));
          if (labels.some((entry) => entry.index < 0)) return null;
          const indexes = labels.map((entry) => entry.index);
          const first = Math.min(...indexes);
          const last = Math.max(...indexes);
          // Only use this fallback when the labels form one compact grid row.
          if (last - first > labels.length + 2) return null;
          const values = [];
          for (let index = last + 1;
               index < lines.length && values.length < labels.length;
               index += 1) {
            const line = lines[index];
            if (/^-?[0-9][0-9,.]*$/.test(line)) values.push(numberFrom(line));
            else if (values.length > 0) break;
          }
          if (values.length !== labels.length) return null;
          const result = {};
          labels.sort((left, right) => left.index - right.index)
            .forEach((entry, index) => { result[entry.key] = values[index]; });
          return result;
        })();
        const balanceValue = (key) => groupedBalances?.[key] ||
          numberFrom(valueAfter(balanceDefinitions[key]));
        const relevant = [];
        lines.forEach((line, index) => {
          if (!allLabels.some((label) => line.includes(label))) return;
          for (let offset = 0; offset <= 2; offset += 1) {
            const candidate = lines[index + offset];
            if (candidate && !relevant.includes(candidate)) relevant.push(candidate);
          }
        });
        const mask = (value) => value
          .replace(/[A-Za-z0-9+_\/=.-]{12,}/g, '<id>')
          .replace(/[0-9a-f]{12,}/gi, '<id>');
        const accountId = valueAfter(definitions.accountId);
        const browserId = valueAfter(definitions.browserId);
        return {
          wallet: location.pathname.includes('/wallet/') ||
            lines.some((line) => line.includes('支払いと送金') ||
              line.includes('Payment and transfer')),
          accountId,
          browserId,
          balances: {
            available: balanceValue('available'),
            unverified: balanceValue('unverified'),
            needsUpdate: balanceValue('needsUpdate'),
            scheduled: balanceValue('scheduled'),
            total: balanceValue('total')
          },
          diagnostic: relevant.slice(0, 30).map(mask)
        };
      })()
    JS

    MEDIA_STATE_JS = <<~'JS'.freeze
      (() => {
        const normalize = (value) => (value || '').replace(/\s+/g, ' ').trim();
        const editor = document.querySelector('textarea[name="text"]');
        const root = editor?.closest('form') || editor?.parentElement?.parentElement || document;
        let inputs = Array.from(root.querySelectorAll('input[type="file"]'));
        if (inputs.length === 0) inputs = Array.from(document.querySelectorAll('input[type="file"]'));
        const imageInput = inputs.find((input) =>
          (input.accept || '').toLowerCase().includes('image')) || inputs[0] || null;
        const images = Array.from(root.querySelectorAll('img'))
          .filter((image) => !image.classList.contains('user-face') &&
            (image.currentSrc || image.src));
        const lines = (document.body?.innerText || '')
          .split(/\r?\n/).map(normalize).filter(Boolean);
        const denLines = lines.filter((line) =>
          /(?:[0-9][0-9,.]*\s*DEN|DEN\s*[0-9][0-9,.]*)/i.test(line));
        const statusLines = lines.filter((line) =>
          /添付ファイル|メディア|準備中|読み込み完了|保存中|attachment|media|prepar|loading/i.test(line));
        const mask = (value) => value
          .replace(/[A-Za-z0-9+_\/=.-]{12,}/g, '<id>')
          .replace(/[0-9a-f]{12,}/gi, '<id>');
        return {
          hasInput: !!imageInput,
          inputCount: inputs.length,
          accept: imageInput?.accept || '',
          multiple: !!imageInput?.multiple,
          fileCount: imageInput?.files?.length || 0,
          previewCount: images.length,
          requiredDen: (() => {
            const total = denLines.find((line) => /total\s*cost|合計|総額/i.test(line));
            const source = total || (denLines.length === 1 ? denLines[0] : null);
            const match = source && source.match(/(?:([0-9][0-9,.]*)\s*DEN|DEN\s*([0-9][0-9,.]*))/i);
            return match ? (match[1] || match[2]) : null;
          })(),
          denLines: Array.from(new Set(denLines)).slice(0, 10),
          statusLines: Array.from(new Set(statusLines)).slice(0, 10).map(mask)
        };
      })()
    JS

    VERIFY_UNVERIFIED_JS = <<~'JS'.freeze
      (() => {
        const normalize = (value) => (value || '').replace(/\s+/g, ' ').trim();
        const labels = ['未検証', 'Unverified'];
        const visible = (node) => !!(node.offsetWidth || node.offsetHeight || node.getClientRects().length);
        const interactive = Array.from(document.querySelectorAll(
          'button, a, [role="button"], summary, input[type="button"], input[type="submit"]'));
        let target = interactive.find((node) => visible(node) &&
          labels.includes(normalize(node.innerText || node.value || node.textContent)));
        if (!target) {
          const label = Array.from(document.querySelectorAll('span, div, dt, th, p'))
            .find((node) => visible(node) && labels.includes(normalize(node.textContent)));
          // Jotterのウォレット行はbutton/linkとは限らず、親要素の
          // click handlerが子要素からのbubblingを受け取る構造がある。
          // 文字要素そのものをクリックすれば、その構造でも作動する。
          target = label?.closest('button, a, [role="button"], summary') || label;
        }
        if (!target) return false;
        target.click();
        return true;
      })()
    JS

    def initialize(savepoint_url:, account_name: nil, browser: nil,
                   profile: BrowserProfile.new, headless: false, timeout: 20,
                   auth_timeout: AUTH_TIMEOUT, confirmation_timeout: 40,
                   wallet_browser_id_timeout: 60,
                   savepoint_settle_seconds: SAVEPOINT_SETTLE_SECONDS,
                   savepoint_attempts: SAVEPOINT_ATTEMPTS,
                   shutdown_timeout: 5, process_tree_killer: nil,
                   profile_process_finder: nil,
                   logger: nil,
                   sleeper: ->(seconds) { sleep seconds })
      @savepoint_url = savepoint_url.to_s.strip
      @account_name = account_name.to_s.strip
      @browser = browser
      @profile = profile
      @headless = headless
      @timeout = timeout
      @auth_timeout = auth_timeout
      @confirmation_timeout = confirmation_timeout
      @wallet_browser_id_timeout = wallet_browser_id_timeout
      @savepoint_settle_seconds = savepoint_settle_seconds
      @savepoint_attempts = Integer(savepoint_attempts)
      raise "Jotterのセーブポイント復元回数は1以上で指定してください" unless @savepoint_attempts.positive?
      @shutdown_timeout = Float(shutdown_timeout)
      @process_tree_killer = process_tree_killer || method(:kill_process_tree)
      @profile_process_finder = profile_process_finder || method(:jotter_profile_process_ids)
      @logger = logger
      @sleeper = sleeper
      @owns_browser = browser.nil?
      raise "Jotterのsavepoint_urlが未設定です" if @savepoint_url.empty?
    end

    def smoke
      open_authenticated_home
      raise "Jotterの投稿フォームを開けません" unless open_composer_with_recovery
      editor = wait_for { safe_at_css(TEXT_SELECTOR) }
      submit = wait_for { safe_at_css(SUBMIT_SELECTOR) }
      public_option = safe_evaluate(SET_PUBLIC_JS)
      { "hasEditor" => !!editor, "hasSubmit" => !!submit, "hasPublic" => !!public_option }
    ensure
      close_owned_browser
    end

    def wallet_smoke
      open_wallet_state
    ensure
      close_owned_browser
    end

    def wallet_hold
      state = open_wallet_state
      yield state if block_given?
      @sleeper.call(2)
      safe_evaluate(WALLET_STATE_JS) || state
    ensure
      close_owned_browser
    end

    # Only the managed hold uses this. Never create a tab to probe liveness.
    def maintain_wallet_hold(check_interval: 15, &stopping)
      ticks = misses = 0
      recovery_pending = false
      until stopping.call
        @sleeper.call(1)
        ticks += 1
        next if ticks < check_interval
        break if stopping.call

        ticks = 0
        route = wallet_hold_route
        misses = route == true ? 0 : misses + 1
        recovery_pending = false if route == true
        next if misses < 2
        break if stopping.call
        raise "Jotter常駐hold: 復帰後もウォレットを保持できません" if recovery_pending

        reuse_tab = !route.nil?
        status(reuse_tab ? "Jotter常駐hold: ウォレットを同じタブで開き直します" :
                           "Jotter常駐hold: 専用Chromeとの接続が切れたため1回だけ起動し直します")
        close_owned_browser(disconnected: true) unless reuse_tab
        break if stopping.call

        open_wallet_state(require_browser_id: false, reuse_tab: reuse_tab, retry_in_same_tab: true)
        raise "Jotter常駐hold: ウォレットへ復帰できません" unless wallet_hold_route == true

        status("Jotter常駐hold: ウォレットへ復帰しました")
        recovery_pending = true
        misses = 0
      end
    end

    def wallet_verify(required_den: 90, attempts: 3, verification_timeout: 180,
                      expected_browser_id_fingerprint: nil)
      state = open_wallet_state
      verify_wallet_identity!(state, expected_browser_id_fingerprint) if expected_browser_id_fingerprint
      yield state if block_given?
      verify_wallet_den(state, required_den: required_den, attempts: attempts,
                        verification_timeout: verification_timeout)
    ensure
      close_owned_browser
    end

    def media_smoke(path)
      absolute = File.expand_path(path.to_s)
      raise "Jotter画像ファイルが見つかりません: #{path}" unless File.file?(absolute)

      open_authenticated_home
      raise "Jotterの投稿フォームを開けません" unless open_composer_with_recovery
      wait_for { safe_at_css(TEXT_SELECTOR) } ||
        raise("Jotterの本文入力欄が見つかりません")
      raise "Jotterの公開範囲を「公開」にできません" unless safe_evaluate(SET_PUBLIC_JS)

      before = safe_evaluate(MEDIA_STATE_JS) || {}
      with_fresh_node(
        -> { safe_at_css('input[type="file"][accept*="image"]') || safe_at_css(MEDIA_SELECTOR) },
        "Jotterの画像入力欄が見つかりません") { |input| input.select_file(absolute) }

      attached = wait_for(timeout: [@auth_timeout, 60].max) do
        state = safe_evaluate(MEDIA_STATE_JS)
        state if state && (state["fileCount"].to_i.positive? ||
          state["previewCount"].to_i > before["previewCount"].to_i)
      end
      raise "Jotterの画像選択を確認できません: #{absolute}" unless attached

      @sleeper.call(3)
      safe_evaluate(MEDIA_STATE_JS) || attached
    ensure
      close_owned_browser
    end

    def post(text:, media_paths: [], expected_browser_id_fingerprint: nil,
             failure_screenshot_path: nil)
      submission_started = false
      paths = Array(media_paths).first(1)
      wallet = nil
      unless paths.empty?
        wallet = open_wallet_state(require_browser_id: false, reuse_after_account_failure: true)
        verify_wallet_identity!(wallet, expected_browser_id_fingerprint)
        wallet = verify_wallet_den(wallet, required_den: 90).fetch("after")
      else
        open_authenticated_home(reuse_after_account_failure: true)
      end

      return_to_home || raise("Jotterのホーム画面を確認できません")
      existing_urls = safe_evaluate(POST_URLS_JS) || []
      raise "Jotterの投稿フォームを開けません" unless open_composer_with_recovery

      with_fresh_node(
        -> { safe_at_css(TEXT_SELECTOR) }, "Jotterの本文入力欄が見つかりません") do |editor|
        editor.click.type(text)
      end
      raise "Jotterの公開範囲を「公開」にできません" unless safe_evaluate(SET_PUBLIC_JS)

      unless paths.empty?
        media_state = attach_media(paths.first)
        required_den = den_number(media_state["requiredDen"])
        raise "Jotterの画像投稿に必要なDENを確認できません" unless required_den.positive?

        available = den_number(wallet.dig("balances", "available"))
        if available < required_den
          raise "Jotter画像投稿には#{required_den} DEN必要ですが、利用可能DENは#{available}です。" \
                "jotter_wallet_holdで振替後、jotter_wallet_verifyを実行してください"
        end
        status("Jotter: 画像1枚 必要DEN=#{required_den} 利用可能DEN=#{available}")
      end

      submit = wait_for { safe_at_css(SUBMIT_SELECTOR) }
      raise "JotterのPostボタンが見つかりません" unless submit
      verification_not_before = (Time.now - 10 * 60).iso8601
      submission_started = true
      submit.click

      expected = text[0, 40]
      url = wait_for(timeout: @confirmation_timeout) do
        click_post_confirmations
        safe_evaluate(POST_URL_JS, expected, existing_urls, verification_not_before)
      end
      raise "Jotterの新しい公開投稿を確認できません" unless url

      browser.goto(url) unless safe_evaluate(AT_POST_URL_JS, url)
      detail = wait_for(timeout: @confirmation_timeout) do
        click_post_confirmations
        safe_evaluate(POST_DETAIL_JS, expected, verification_not_before)
      end
      raise "Jotterの新しい公開投稿の個別画面を確認できません" unless detail
      { posted: true, url: url }
    rescue StandardError => e
      capture_failure_screenshot(failure_screenshot_path)
      raise(submission_started ? DeliveryUnknownError.wrap(e, context: "Jotter送信後") : e)
    ensure
      close_owned_browser
    end

    private

    def click_post_confirmations
      clicked = 0
      MAX_POST_CONFIRMATIONS.times do
        confirm = safe_at_xpath(CONFIRM_XPATH)
        break unless confirm

        begin
          confirm.click
          clicked += 1
        rescue StandardError => e
          raise unless node_not_found_error?(e)
        end
        @sleeper.call(0.2)
      end
      status("Jotter: 確認ダイアログのOKを#{clicked}回押下") if clicked.positive?
      clicked
    end

    def den_number(value)
      value.to_s.delete(",").to_i
    end

    def wallet_fingerprint(value)
      text = value.to_s.strip
      return nil if text.empty?

      Digest::SHA256.hexdigest("jotter-wallet-v1\0#{text}")[0, 12]
    end

    def verify_wallet_identity!(state, expected)
      expected = expected.to_s.strip
      raise "Jotter Browser IDの保存済み基準がありません。jotter_wallet_smokeを実行してください" if expected.empty?

      current = wallet_fingerprint(state["browserId"])
      unless current
        status("Jotter: Browser IDは画面に未表示（確認済み専用プロファイルを継続使用）")
        return
      end
      raise "Jotter Browser IDが保存済み基準と一致しません" unless current == expected

      status("Jotter: Browser ID一致（fingerprint=#{current}）")
    end

    def verify_wallet_den(state, required_den:, attempts: 3, verification_timeout: 180)
      available = den_number(state.dig("balances", "available"))
      return { "status" => "already_available", "attempts" => 0,
               "before" => state, "after" => state } if available >= required_den

      unverified = den_number(state.dig("balances", "unverified"))
      if available + unverified < required_den
        needs_update = den_number(state.dig("balances", "needsUpdate"))
        scheduled = den_number(state.dig("balances", "scheduled"))
        reported_total = den_number(state.dig("balances", "total"))
        categorized_total = available + unverified + needs_update + scheduled
        total = [reported_total, categorized_total].max
        breakdown = "必要#{required_den}、利用可能#{available}、未検証#{unverified}、" \
                    "要更新#{needs_update}、入金予定#{scheduled}、合計#{total}"

        if available + unverified + needs_update >= required_den
          raise "Jotterの利用可能DENが不足しています（#{breakdown}）。" \
                "要更新DENが利用可能になるまでjotter_wallet_holdで専用Chromeを開いて待つか、" \
                "時間がなければ振り替えてください"
        end
        if categorized_total >= required_den && scheduled.positive?
          raise "Jotterの利用可能DENが不足しています（#{breakdown}）。" \
                "入金予定DENの反映を待つか、jotter_wallet_holdで振り替えてください"
        end
        if total >= required_den
          raise "Jotterの利用可能DENが不足しています（#{breakdown}）。" \
                "jotter_wallet_holdで専用Chromeを開き、利用可能への更新を待ってください"
        end

        raise "JotterのDENが不足しています（#{breakdown}）。" \
              "jotter_wallet_holdで振り替えてください"
      end

      before = state
      attempts.times do |index|
        status("Jotter: 未検証DENの検証要求 #{index + 1}/#{attempts}")
        raise "Jotterの未検証DENを押せません" unless safe_evaluate(VERIFY_UNVERIFIED_JS)

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        next_report = 30
        loop do
          @sleeper.call(5)
          candidate = safe_evaluate(WALLET_STATE_JS)
          if candidate
            state = candidate
            available = den_number(state.dig("balances", "available"))
            if available >= required_den
              return { "status" => "available", "attempts" => index + 1,
                       "before" => before, "after" => state }
            end
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
          if elapsed >= next_report
            status("Jotter: DEN検証待ち #{elapsed.to_i}/#{verification_timeout}秒 " \
                   "利用可能=#{available}")
            next_report += 30
          end
          break if elapsed >= verification_timeout
        end
      end
      raise "Jotterの利用可能DENが#{required_den}以上になりませんでした（現在#{available}）"
    end

    def attach_media(path)
      absolute = File.expand_path(path.to_s)
      raise "Jotter画像ファイルが見つかりません: #{path}" unless File.file?(absolute)

      before = safe_evaluate(MEDIA_STATE_JS) || {}
      with_fresh_node(
        -> { safe_at_css('input[type="file"][accept*="image"]') || safe_at_css(MEDIA_SELECTOR) },
        "Jotterの画像入力欄が見つかりません") { |input| input.select_file(absolute) }
      attached = wait_for(timeout: [@auth_timeout, 60].max) do
        candidate = safe_evaluate(MEDIA_STATE_JS)
        candidate if candidate && (candidate["fileCount"].to_i.positive? ||
          candidate["previewCount"].to_i > before["previewCount"].to_i)
      end
      raise "Jotterの画像選択を確認できません: #{absolute}" unless attached

      @sleeper.call(3)
      safe_evaluate(MEDIA_STATE_JS) || attached
    end

    def with_fresh_node(finder, missing_message)
      last_error = nil
      NODE_ACTION_ATTEMPTS.times do
        node = wait_for { finder.call }
        raise missing_message unless node

        begin
          return yield node
        rescue StandardError => e
          raise unless node_not_found_error?(e)

          last_error = e
          @sleeper.call(0.2)
        end
      end
      raise last_error
    end

    def node_not_found_error?(error)
      error.class.name.end_with?("NodeNotFoundError")
    end

    def wallet_hold_route
      return nil unless @page || @browser

      safe_evaluate(WALLET_ROUTE_JS)
    end

    def open_wallet_state(require_browser_id: true, reuse_tab: false, retry_in_same_tab: false,
                          reuse_after_account_failure: false)
      open_authenticated_home(reuse_tab: reuse_tab, retry_in_same_tab: retry_in_same_tab,
                              reuse_after_account_failure: reuse_after_account_failure)
      goto_safely(WALLET_URL)
      last_state = nil
      ready = wait_for(timeout: @auth_timeout) do
        last_state = safe_evaluate(WALLET_STATE_JS)
        last_state && last_state["wallet"]
      end
      raise "Jotterのウォレット画面を確認できません" unless ready

      # Wallet values and the peer-dependent Browser ID may appear after the
      # route itself becomes visible.
      @sleeper.call(2)
      state = safe_evaluate(WALLET_STATE_JS) || last_state
      state = recover_zero_wallet_state(state)
      if require_browser_id && !state["browserId"]
        status("Jotter: Browser ID表示を最大#{@wallet_browser_id_timeout}秒待機")
        observed = wait_for(timeout: @wallet_browser_id_timeout) do
          candidate = safe_evaluate(WALLET_STATE_JS)
          candidate if candidate && candidate["browserId"]
        end
        state = observed if observed
      end
      state
    end

    def recover_zero_wallet_state(state)
      return state unless wallet_balances_all_zero?(state)

      WALLET_ZERO_BALANCE_RELOAD_ATTEMPTS.times do |index|
        status("Jotter: ウォレット残高が全項目0のため再読込 " \
               "#{index + 1}/#{WALLET_ZERO_BALANCE_RELOAD_ATTEMPTS}")
        goto_safely(WALLET_URL)
        @sleeper.call(WALLET_RELOAD_SETTLE_SECONDS)
        last_state = nil
        recovered = wait_for(timeout: @auth_timeout) do
          candidate = safe_evaluate(WALLET_STATE_JS)
          next unless candidate && candidate["wallet"]

          last_state = candidate
          candidate unless wallet_balances_all_zero?(candidate)
        end
        return recovered if recovered

        state = last_state if last_state
      end
      status("Jotter: 再読込後もウォレット残高が全項目0")
      state
    end

    def wallet_balances_all_zero?(state)
      balances = state && state["balances"]
      return false unless balances.is_a?(Hash)

      WALLET_BALANCE_KEYS.all? { |key| den_number(balances[key]).zero? }
    end

    def open_authenticated_home(reuse_tab: false, retry_in_same_tab: false,
                                reuse_after_account_failure: false)
      attempts = retry_in_same_tab ? 2 : @savepoint_attempts
      account_check_failed = false
      attempts.times do |index|
        reuse_after_failure = (retry_in_same_tab && index.positive?) || account_check_failed
        if reuse_after_failure
          break unless @page || @browser

          context = retry_in_same_tab ? "Jotter常駐hold" : "Jotter"
          status("#{context}: 同じタブでセーブポイント復元と本人確認を再試行")
        end
        status("Jotter: セーブポイント復元を試行 #{index + 1}/#{attempts}")
        if @owns_browser && !reuse_tab && !reuse_after_failure
          begin
            launch_uncontrolled_savepoint
          rescue DeferredRetryError => e
            raise if retry_in_same_tab || index == attempts - 1 || e.message.include?("終了コード0")

            status("Jotter: 専用Chromeの起動を確認できないため再起動")
            next
          end
        else
          goto_safely(@savepoint_url)
          status("Jotter: 暗号処理のため#{@savepoint_settle_seconds}秒間、画面へ触れずに待機")
          @sleeper.call(@savepoint_settle_seconds)
        end
        last_state = nil
        ready = wait_for(timeout: @auth_timeout) do
          last_state = safe_evaluate(SAVEPOINT_READY_JS)
          last_state && (last_state["ready"] || last_state["sessionReady"] ||
            last_state["loadingHome"])
        end
        unless ready
          status("Jotter: 復元完了後のホーム画面を確認できません")
          if last_state
            status("Jotter: 状態 hash=#{last_state['hashPresent'] ? 'あり' : 'なし'} " \
                   "welcome=#{last_state['welcome'] ? 'はい' : 'いいえ'} " \
                   "wallet=#{last_state['hasWallet'] ? 'あり' : 'なし'} " \
                   "user-face=#{last_state['hasUserFace'] ? 'あり' : 'なし'} " \
                   "document=#{last_state['documentReady']}")
          else
            status("Jotter: 画面状態の取得自体がタイムアウトしました")
          end
          next
        end
        if last_state["loadingHome"]
          status("Jotter: ログイン済みホームが読み込み中のため再読込")
          unless reload_authenticated_home
            status("Jotter: 読み込み中のホームを回復できません")
            next
          end
          status("Jotter: 読み込み中のホームを再表示")
        elsif last_state["ready"]
          status("Jotter: 復元完了後のホーム画面を確認")
        else
          status("Jotter: ログイン済みの別画面を確認（ホーム復帰を試行）")
          unless return_to_home
            status("Jotter: ログイン済み画面からホーム復帰に失敗")
            next
          end
          status("Jotter: ログイン済み画面からホームを再表示")
        end
        @sleeper.call(1)
        unless correct_account?(reload_on_unavailable: true)
          # Reuse the already connected tab for the rest of this job's
          # attempts. Never relaunch Chrome just because the account UI failed.
          account_check_failed = reuse_after_account_failure
          next
        end

        home_ready = return_to_home
        if home_ready
          status("Jotter: #{@account_name.empty? ? 'ログイン済み' : @account_name} を確認")
          return true
        end
        status("Jotter: 本人確認後のホーム再表示に失敗")
      end
      suffix = @account_name.empty? ? "" : "（期待するアカウント: #{@account_name}）"
      raise DeferredRetryError, "Jotterのセーブポイントを復元できません#{suffix}"
    end

    def reload_authenticated_home
      safe_evaluate(HOME_RESET_JS)
      status("Jotter: ホーム再読込後#{@savepoint_settle_seconds}秒間、暗号処理を待機")
      @sleeper.call(@savepoint_settle_seconds)
      ready = wait_for(timeout: @auth_timeout) do
        state = safe_evaluate(LOGGED_IN_JS)
        state if authenticated_home_state?(state)
      end
      report_partial_home_session(ready) if ready
      !!ready
    end

    def open_composer_with_recovery
      opened = wait_for(timeout: @auth_timeout) { safe_evaluate(OPEN_COMPOSER_JS) }
      return true if opened

      status("Jotter: 投稿フォームを開けないためホームを再読込")
      unless reload_authenticated_home
        status("Jotter: 投稿前のセッションを再確認できません")
        return false
      end
      status("Jotter: 投稿前のセッションを再確認")
      unless correct_account?
        status("Jotter: 投稿前のアカウントを再確認できません")
        return false
      end

      # Account verification can itself leave the account/network panel open.
      # Reload once more so the retry starts from a clean home screen.
      unless reload_authenticated_home
        status("Jotter: アカウント再確認後のホームを表示できません")
        return false
      end
      status("Jotter: 投稿フォームを再試行")
      opened = wait_for(timeout: @auth_timeout) { safe_evaluate(OPEN_COMPOSER_JS) }
      status("Jotter: ホーム再読込後に投稿フォームを確認") if opened
      !!opened
    end

    def correct_account?(reload_on_unavailable: false)
      return true if @account_name.empty?

      name = read_account_name
      if !name && reload_on_unavailable
        status("Jotter: アカウントUI未表示のためホームを再読込")
        return false unless reload_authenticated_home

        status("Jotter: ホーム再読込後にアカウントを再確認")
        name = read_account_name
      end
      unless name
        status("Jotter: アカウント表示名を確認できません")
        return false
      end
      if name == @account_name
        status("Jotter: 期待するアカウント表示名と一致")
        true
      else
        status("Jotter: 別のアカウントが復元されたため再試行")
        false
      end
    end

    def read_account_name
      name = safe_evaluate(ACCOUNT_NAME_JS)
      return name if name

      status("Jotter: アカウント設定の表示を待機")
      available = wait_for(timeout: @auth_timeout) do
        # The display name can appear in the network view while the account
        # button is still unavailable. Observe both before forcing a reload.
        name = safe_evaluate(ACCOUNT_NAME_JS)
        name || safe_evaluate(OPEN_ACCOUNT_JS)
      end
      unless available
        status("Jotter: アカウント設定を開けません")
        return nil
      end
      name || wait_for(timeout: @auth_timeout) { safe_evaluate(ACCOUNT_NAME_JS) }
    end

    def return_to_home
      goto_safely(HOME_URL)
      ready = wait_for(timeout: [@auth_timeout, 10].min) do
        state = safe_evaluate(LOGGED_IN_JS)
        state if authenticated_home_state?(state)
      end
      if ready
        report_partial_home_session(ready)
        return true
      end

      status("Jotter: 本人確認画面を閉じるためホームを再読込")
      safe_evaluate(HOME_RESET_JS)
      ready = wait_for(timeout: @auth_timeout) do
        state = safe_evaluate(LOGGED_IN_JS)
        state if authenticated_home_state?(state)
      end
      report_partial_home_session(ready) if ready
      !!ready
    end

    def authenticated_home_state?(state)
      state && state["home"] && (state["loggedIn"] || state["sessionReady"])
    end

    def report_partial_home_session(state)
      return if state["loggedIn"]

      status("Jotter: ログインUIは一部読込中ですがセッションを確認")
    end

    def status(message)
      @logger&.call(message)
    end

    def goto_safely(url)
      if browser.respond_to?(:page) && browser.page.respond_to?(:client)
        browser.page.client.command("Page.navigate", async: true, url: url)
      else
        browser.goto(url)
      end
      true
    rescue StandardError
      # Jotterのセーブポイント処理はload完了前にSPA遷移することがある。
      # 現在画面は後続のポーリングで判定する。
      false
    end

    def launch_uncontrolled_savepoint
      close_owned_browser
      stop_orphaned_profile_chrome
      port = available_port
      args = [
        "--remote-debugging-port=#{port}",
        "--user-data-dir=#{@profile.profile_dir('jotter')}",
        "--no-first-run",
        "--no-default-browser-check",
        @savepoint_url
      ]
      @chrome_pid = Process.spawn(@profile.chrome_path, *args, out: File::NULL, err: File::NULL)
      wait_for_debugger(port)
      status("Jotter: 素のChromeで#{@savepoint_settle_seconds}秒間、暗号処理を待機")
      @sleeper.call(@savepoint_settle_seconds)

      require "ferrum"
      @browser = Ferrum::Browser.new(
        url: "http://127.0.0.1:#{port}",
        timeout: @timeout,
        process_timeout: 60,
        pending_connection_errors: false)
      @page = select_jotter_page
      @page.on(:dialog) { |dialog| dialog.accept }
      status("Jotter: 暗号処理後のChromeへ自動操作を接続")
    rescue StandardError
      close_owned_browser
      raise
    end

    def stop_orphaned_profile_chrome
      status("Jotter: 専用Chromeの残存を確認します")
      pids = @profile_process_finder.call(@profile.profile_dir("jotter"))
      return if pids.empty?

      status("Jotter: 残っている専用Chromeを#{pids.length}件停止")
      pids.each { |pid| @process_tree_killer.call(pid) }
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @shutdown_timeout
      loop do
        remaining = @profile_process_finder.call(@profile.profile_dir("jotter"))
        return if remaining.empty?
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        @sleeper.call(0.1)
      end
      raise DeferredRetryError, "Jotter専用Chromeの残存プロセスを停止できません"
    end

    def jotter_profile_process_ids(profile_dir)
      return [] unless Gem.win_platform?

      escaped = File.expand_path(profile_dir).tr("/", "\\").gsub("'", "''")
      script = <<~'POWERSHELL'
        $ErrorActionPreference = 'Stop'
        $target = [regex]::Escape('__PROFILE_DIR__'.TrimEnd('\'))
        $profileArg = '(?:^|\s)(?:"--user-data-dir=' + $target + '\\?"|--user-data-dir=(?:"' + $target + '\\?"|' + $target + '\\?))(?=\s|$)'
        Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" |
          Where-Object {
            if (-not $_.CommandLine) { return $false }
            $command = $_.CommandLine.Replace('/', '\')
            $command -match $profileArg -and $command -notmatch '\s--type='
          } |
          ForEach-Object { [Console]::Out.WriteLine($_.ProcessId) }
      POWERSHELL
      script = script.sub("__PROFILE_DIR__") { escaped }
      stdout, stderr, status = TaskStatus.capture3_with_timeout(
        "powershell.exe", "-NoProfile", "-NonInteractive",
        "-ExecutionPolicy", "Bypass", "-Command", script, timeout: 10)
      unless status.success?
        message = stderr.to_s.dup.force_encoding(Encoding::UTF_8).scrub.strip
        message = "終了コード#{status.exitstatus}" if message.empty?
        raise DeferredRetryError, "Jotter専用Chromeの残存確認に失敗しました: #{message}"
      end
      stdout.lines.filter_map do |line|
        Integer(line.strip, exception: false)
      end.uniq
    rescue TaskStatus::CommandTimedOut
      raise DeferredRetryError, "Jotter専用Chromeの残存確認がタイムアウトしました"
    end

    def available_port
      server = TCPServer.new("127.0.0.1", 0)
      server.addr[1]
    ensure
      server&.close
    end

    def select_jotter_page
      pages = []
      page = wait_for(timeout: 15) do
        pages = @browser.pages
        find_jotter_page(pages)
      end
      unless page
        status("Jotter: 起動時のJotterタブが見つからないためセーブポイントを再表示")
        recovery_page = pages.reverse.first || @browser.pages.reverse.first
        raise "Jotter用Chromeに操作可能なタブが見つかりません" unless recovery_page

        @page = recovery_page
        goto_safely(@savepoint_url)
        status("Jotter: 再表示後#{@savepoint_settle_seconds}秒間、暗号処理を待機")
        @sleeper.call(@savepoint_settle_seconds)
        pages = @browser.pages
        page = wait_for(timeout: 15) do
          pages = @browser.pages
          find_jotter_page(pages)
        end
      end
      raise "Jotter用Chromeにjotter.meのタブが見つかりません" unless page

      status("Jotter: 開いている#{pages.size}タブからJotterタブを選択")
      page
    end

    def find_jotter_page(pages)
      pages.reverse.find do |candidate|
        uri = URI(candidate.current_url)
        uri.host == "jotter.me"
      rescue StandardError
        false
      end
    end

    def wait_for_debugger(port,
                          monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                          process_status_probe: -> { chrome_process_exit_detail })
      deadline = monotonic_clock.call + CHROME_STARTUP_TIMEOUT
      uri = URI("http://127.0.0.1:#{port}/json/version")
      exit_detail = nil
      loop do
        exit_detail ||= process_status_probe.call
        begin
          response = Net::HTTP.start(uri.host, uri.port, open_timeout: 1, read_timeout: 1) do |http|
            http.get(uri.request_uri)
          end
          return true if response.is_a?(Net::HTTPSuccess)
        rescue StandardError
          # Chromeのデバッグポート起動待ち。
        end
        if monotonic_clock.call >= deadline
          detail = exit_detail || "Chromeプロセスは起動中"
          raise DeferredRetryError, "Jotter用Chromeの起動を確認できません（#{detail}）"
        end
        @sleeper.call(0.2)
      end
    end

    def chrome_process_exit_detail
      return unless @chrome_pid

      result = Process.waitpid2(@chrome_pid, Process::WNOHANG)
      return unless result

      status = result.last
      return "終了コード#{status.exitstatus}" if status.exited?
      return "シグナル#{status.termsig}で終了" if status.signaled?

      "起動直後に終了"
    rescue Errno::ECHILD, Errno::ESRCH, Errno::EINVAL
      nil
    end

    def close_owned_browser(disconnected: false)
      return unless @owns_browser

      if @browser
        status("Jotter: 切断済みChromeの接続を破棄します") if disconnected
        close_browser_step("Chrome終了要求") { @browser.close } if @chrome_pid && !disconnected
        close_browser_step("Chrome接続の終了") { @browser.quit }
      end
    ensure
      @page = nil
      @browser = nil
      reap_chrome_process
    end

    def close_browser_step(label)
      Timeout.timeout([@shutdown_timeout, 0.1].max) { yield }
    rescue Timeout::Error
      status("Jotter: #{label}がタイムアウトしました。専用Chromeのプロセス確認へ進みます")
    rescue StandardError => e
      status("Jotter: #{label}を完了できませんでした（#{e.class}）")
    end

    def reap_chrome_process
      return unless @chrome_pid

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @shutdown_timeout
      loop do
        waited = Process.waitpid(@chrome_pid, Process::WNOHANG)
        return if waited
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        @sleeper.call(0.1)
      end
      status("Jotter: 専用Chromeが終了しないためプロセスツリーを停止")
      @process_tree_killer.call(@chrome_pid)
      reap_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
      loop do
        waited = Process.waitpid(@chrome_pid, Process::WNOHANG)
        break if waited || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= reap_deadline
        @sleeper.call(0.1)
      end
    rescue Errno::ECHILD, Errno::ESRCH, Errno::EINVAL
      nil
    ensure
      @chrome_pid = nil
    end

    def kill_process_tree(pid)
      if Gem.win_platform?
        return system(
          "taskkill.exe", "/PID", pid.to_s, "/T", "/F",
          out: File::NULL, err: File::NULL)
      end

      Process.kill("TERM", pid)
      true
    rescue Errno::ECHILD, Errno::ESRCH, Errno::EPERM, Errno::EINVAL
      false
    end

    def safe_evaluate(script, *args)
      browser.evaluate(script, *args)
    rescue StandardError
      # SPA遷移中は実行コンテキストが破棄されるか、CDP応答が時間切れになる。
      nil
    end

    def safe_at_css(selector)
      browser.at_css(selector)
    rescue StandardError
      nil
    end

    def safe_at_xpath(selector)
      browser.at_xpath(selector)
    rescue StandardError
      nil
    end

    def capture_failure_screenshot(path)
      return false if path.to_s.empty? || !@browser

      FileUtils.mkdir_p(File.dirname(path))
      browser.screenshot(path: path, full: false)
      true
    rescue StandardError
      false
    end

    def browser
      return @page if @page
      return @browser if @browser

      @browser = begin
        require "ferrum"
        Ferrum::Browser.new(
          browser_path: @profile.chrome_path,
          browser_options: { "user-data-dir" => @profile.profile_dir("jotter") },
          headless: @headless,
          incognito: false,
          timeout: @timeout,
          process_timeout: 60,
          pending_connection_errors: false)
      end
    end

    def wait_for(timeout: @timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        value = yield
        return value if value
        return nil if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        @sleeper.call(0.2)
      end
    end
  end
end
