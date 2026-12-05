require_relative "boot"

require "rails"
# Action Cable は使わないので読み込まない(/cable を開けない)。
%w[
  active_record/railtie
  active_storage/engine
  action_controller/railtie
  action_view/railtie
  action_mailer/railtie
  active_job/railtie
  action_mailbox/engine
  action_text/engine
  rails/test_unit/railtie
].each { |railtie| require railtie }
# ミドルウェアはautoload前に登録されるため明示require(lib/ はautoload対象外)
require_relative "../lib/middleware/request_size_limiter"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module FhirServer
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true

    # 巨大ボディはボディのパース前に413で拒否する。スタック末尾への追加で
    # SSL/HostAuthorization等の検査後・ルーティング前に位置する
    # (paramsのパースはコントローラ到達時に遅延実行されるため間に合う)。
    config.middleware.use RequestSizeLimiter

    # 対話型SMART launchのログイン/同意画面(Oauth::BrowserController)だけが
    # セッションを使う。FHIR API側はBearerトークンのみで、セッションを一切
    # 参照しない — この境界がCSRFの影響範囲をブラウザ3画面に閉じ込める。
    config.middleware.use ActionDispatch::Cookies
    config.middleware.use ActionDispatch::Session::CookieStore,
                          key: "_fhir_server_session",
                          same_site: :lax,
                          httponly: true,
                          secure: Rails.env.production?
  end
end
