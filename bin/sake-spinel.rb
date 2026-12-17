# frozen_string_literal: true

# Shared entry point for standalone Spinel and Fluxpinel.
#   bin/spinel-build && bin/sake-spinel
# It reads the environment of the CRuby server (app.rb): SQLQL_READ_URL,
# SQLQL_WRITE_URL, SAKE_ADMIN_TOKEN, SAKE_ENABLE_CDC, HOST, PORT,
# CF_ACCESS_TEAM_DOMAIN, CF_ACCESS_AUD, SAKE_ADMIN_EMAILS.

unless RUBY_ENGINE == "spinel" && ENV["SPINEL_WORKERS"] == "1"
  abort "sake-spinel: use Spinel with SPINEL_WORKERS=1"
end

if defined?(SAKE_FULL_AOT)
  root = Dir.pwd
else
  root = File.expand_path("..", __dir__)
  $LOAD_PATH.unshift(File.join(root, "vendor/sqlql/lib"))
end

require_relative "../lib/sake_spinel/application"
require_relative "../lib/sake_spinel/http_server"
require_relative "../lib/sake_spinel/oidc"

read_url = ENV.fetch(
  "SQLQL_READ_URL",
  ENV.fetch("DATABASE_URL", "postgres://sqlql_reader:sqlql_reader_dev@localhost:5432/sake")
)
write_url = ENV.fetch(
  "SQLQL_WRITE_URL",
  ENV.fetch("DATABASE_URL", "postgres://sqlql_app:sqlql_app_dev@localhost:5432/sake")
)

allowed_origins = ENV.fetch("ALLOWED_ORIGINS", "").split(",").map(&:strip).reject(&:empty?)
allowed_origins = nil if allowed_origins.empty?

$stdout.sync = true

app = SakeSpinel::Application.new(
  executor: SakeSpinel::Native.build_executor(
    read_url, write_url, Integer(ENV.fetch("SQLQL_STATEMENT_TIMEOUT_MS", "5000"))
  ),
  authenticator: SakeCellar::Authenticator.from_env(
    ENV, jwks_fetcher: SakeSpinel::JwksFetcher.new
  ),
  root_dir: root,
  allowed_origins: allowed_origins,
  start_cdc: ENV.fetch("SAKE_ENABLE_CDC", "true").downcase != "false",
  cdc_url: read_url,
  sse_limit: SakeSpinel::HttpServer::MAX_CONNECTIONS - 1,
  logger: $stdout
)

server = SakeSpinel::HttpServer.new(
  app: app,
  host: ENV.fetch("HOST", "127.0.0.1"),
  port: Integer(ENV.fetch("PORT", "9292")),
  read_timeout: Float(ENV.fetch("SAKE_HTTP_READ_TIMEOUT", "15"))
)

# A trap handler only writes to a pipe; the thread below does the work.
shutdown_r, shutdown_w = IO.pipe
Thread.new do
  shutdown_r.read(1)
  server.stop
  app.stream_registry.close_all
end
%w[INT TERM].each do |sig|
  Signal.trap(sig) do
    shutdown_w.write_nonblock(".")
  rescue StandardError
    nil
  end
end

puts "sake-spinel (#{RUBY_ENGINE} #{RUBY_VERSION}) listening on http://#{ENV.fetch('HOST', '127.0.0.1')}:#{server.port}"
server.run
app.shutdown
