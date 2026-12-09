# frozen_string_literal: true

require_relative "lib/sake_cellar/app"

read_url = ENV.fetch(
  "SQLQL_READ_URL",
  ENV.fetch("DATABASE_URL", "postgres://sqlql_reader:sqlql_reader_dev@localhost:5432/sake")
)
write_url = ENV.fetch(
  "SQLQL_WRITE_URL",
  ENV.fetch("DATABASE_URL", "postgres://sqlql_app:sqlql_app_dev@localhost:5432/sake")
)

raw_executor = SQLQL::Adapters::Pg::Executor.new(
  read_url: read_url,
  write_url: write_url,
  statement_timeout_ms: Integer(ENV.fetch("SQLQL_STATEMENT_TIMEOUT_MS", 5000))
)
executor = SakeCellar::ThreadSafeExecutor.new(raw_executor)

allowed_origins = ENV["ALLOWED_ORIGINS"]&.split(",")&.map(&:strip)&.reject(&:empty?)
allowed_origins = nil if allowed_origins&.empty?

enable_cdc = ENV.fetch("SAKE_ENABLE_CDC", "true").downcase != "false"

$stdout.sync = true

SAKE_APP = SakeCellar::Application.new(
  executor: executor,
  authenticator: SakeCellar::Authenticator.from_env(ENV),
  root_dir: __dir__,
  allowed_origins: allowed_origins,
  start_cdc: enable_cdc,
  cdc_url: read_url,
  logger: $stdout
)

shutdown_r, shutdown_w = IO.pipe
Thread.new do
  shutdown_r.read(1)
  SAKE_APP.stream_registry.close_all
rescue StandardError
  nil
ensure
  shutdown_r.close unless shutdown_r.closed?
end

%w[INT TERM].each do |sig|
  prev = Signal.trap(sig) do
    begin
      shutdown_w.write_nonblock(".")
    rescue StandardError
      nil
    end
    prev.call if prev.respond_to?(:call)
  end
end

at_exit { SAKE_APP.shutdown }

APP = SAKE_APP
