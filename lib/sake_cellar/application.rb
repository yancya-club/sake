# frozen_string_literal: true

# The application without its runtime: this file requires no gem with a C
# extension. A subclass supplies the SQL parser, the static file handler and
# the CDC listener of its runtime:
#   SakeCellar::Application (app.rb)                     CRuby: pg, pg_query, rack
#   SakeSpinel::Application (sake_spinel/application.rb) Fluxpinel: libpq and
#                                                        libpg_query through FFI

require "json"
require "securerandom"
require "stringio"
require "sqlql"
require "sqlql/adapters/rack/app"
require "sqlql/adapters/rack/sse"
require "sqlql/adapters/mcp/server"

require_relative "../../public/inventory"
require_relative "schema"
if defined?(SAKE_FULL_AOT)
  require_relative "../../build/aot_commands"
else
  require_relative "command_loader"
end
require_relative "auth"

module SakeCellar
  # SSE body with periodic `: keepalive` heartbeats so Cloudflare Tunnel never
  # hits its 100s idle timeout, disconnected clients release Puma threads promptly,
  # and server shutdown closes all active streams immediately.
  class HeartbeatStreamBody
    def initialize(live_query_manager:, subscription:, queue:, registry:, heartbeat_seconds: 20, max_events: nil)
      @live_query_manager = live_query_manager
      @subscription = subscription
      @queue = queue
      @registry = registry
      @heartbeat_seconds = heartbeat_seconds
      @max_events = max_events
      @closed = false
      @mutex = Mutex.new
    end

    def each
      sent = 0
      until closed?
        break if !@max_events.nil? && sent >= @max_events

        update = @queue.pop(timeout: @heartbeat_seconds)
        if update.nil?
          break if closed? || @queue.closed?

          yield ": keepalive\n\n"
          next
        end

        yield SQLQL::Adapters::Rack::SSE.format_event(
          event: update.event_type,
          data: { "rows" => update.rows, "subscription_id" => update.subscription_id }
        )
        sent += 1
      end
    ensure
      close
    end

    def closed?
      @mutex.synchronize { @closed }
    end

    def close
      should_cleanup = @mutex.synchronize do
        return if @closed

        @closed = true
        true
      end
      return unless should_cleanup

      @registry.unregister(self)
      @live_query_manager.unsubscribe(@subscription.id)
      @queue.close if @queue.respond_to?(:close)
    end
  end

  class StreamRegistry
    def initialize(limit)
      @limit = limit
      @mutex = Mutex.new
      @streams = []
    end

    def register(stream)
      @mutex.synchronize do
        return false if @streams.size >= @limit

        @streams << stream
        true
      end
    end

    def unregister(stream)
      @mutex.synchronize { @streams.delete(stream) }
    end

    def close_all
      snapshot = @mutex.synchronize { @streams.dup }
      snapshot.each(&:close)
    end

    def count
      @mutex.synchronize { @streams.length }
    end
  end

  class BaseApplication
    attr_reader :schema, :command_registry, :engine, :live_query_manager,
                :mcp_server, :authenticator, :rack_app, :stream_registry

    def initialize(
      executor:,
      authenticator:,
      root_dir: File.expand_path("../..", __dir__),
      allowed_origins: nil,
      start_cdc: false,
      cdc_url: nil,
      logger: nil,
      sse_heartbeat_seconds: 20,
      sse_limit: Integer(ENV.fetch("PUMA_THREADS", 8)) - 1,
      sse_max_events: nil
    )
      @root_dir = root_dir
      @public_dir = File.join(@root_dir, "public")
      @command_registry = CommandLoader.load_commands(commands_dir: File.join(@root_dir, "db/commands"))
      @executor = executor
      @authenticator = authenticator
      @allowed_origins = allowed_origins
      @logger = logger
      @sse_heartbeat_seconds = sse_heartbeat_seconds
      @sse_max_events = sse_max_events
      @stream_registry = StreamRegistry.new(sse_limit)

      @engine = build_engine(executor: @executor, command_registry: @command_registry, max_rows: 500)
      @schema = @engine.schema

      @live_query_manager = SQLQL::Core::LiveQueryManager.new(engine: @engine, shared_queries: [Inventory::LIVE_SQL])

      @sqlql_rack = SQLQL::Adapters::Rack::App.new(
        engine: @engine,
        path: "/sqlql",
        authenticator: @authenticator,
        allow_anonymous: true,
        default_role: "anonymous",
        allowed_origins: allowed_origins,
        live_query_manager: @live_query_manager,
        sse_max_events: @sse_max_events
      )

      @mcp_server = SQLQL::Adapters::MCP::Server.new(
        engine: @engine,
        server_name: "sake-yancya-club",
        server_version: "1.0.0"
      )

      @static_files = build_static_files(@public_dir)
      @cdc_thread = nil

      start_cdc_listener!(cdc_url) if start_cdc && cdc_url && !cdc_url.empty?
      @rack_app = build_rack_app
    end

    def call(env)
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      status, headers, body = @rack_app.call(env)
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0).round(1)
      log_request(env, status, elapsed_ms, body)
      [status, headers, body]
    rescue StandardError => e
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0).round(1)
      log_line({
        level: "error",
        method: env["REQUEST_METHOD"],
        path: env["PATH_INFO"],
        status: 500,
        duration_ms: elapsed_ms,
        error: "#{e.class}: #{e.message}"
      })
      json_response(500, { "error" => "internal server error" })
    end

    def shutdown
      @stream_registry.close_all
      stop_cdc_listener
      @cdc_thread&.join(2)
      @executor.close if @executor.respond_to?(:close)
    end

    private

    def build_rack_app
      app = self
      lambda do |env|
        req_path = env["PATH_INFO"].to_s
        method = env["REQUEST_METHOD"].to_s.upcase

        if req_path == "/healthz"
          next app.handle_healthz
        end

        if req_path == "/auth/status"
          next app.handle_auth_status(env)
        end

        if req_path == "/mcp"
          next app.handle_mcp(env, method)
        end

        if req_path == "/sqlql" || req_path.start_with?("/sqlql/")
          next app.handle_sqlql(env)
        end

        app.handle_static(env, req_path)
      end
    end

    public

    def handle_healthz
      json_response(200, {
        "status" => "ok",
        "service" => "sake.yancya.club",
        "active_sse_streams" => @stream_registry.count
      })
    end

    def handle_auth_status(env)
      principal = @authenticator.authenticate_env(env)
      if principal.nil?
        return json_response(401, {
          "authenticated" => false,
          "role" => "anonymous",
          "error" => "invalid credentials"
        })
      end

      json_response(200, {
        "authenticated" => !principal.anonymous?,
        "role" => principal.role,
        "actor" => principal.actor,
        "auth_method" => principal.auth_method.to_s,
        "admin_configured" => @authenticator.admin_configured?
      })
    end

    def handle_sqlql(env)
      # Bridge Cloudflare Access JWT header to Bearer when Authorization is absent
      if (env["HTTP_AUTHORIZATION"].nil? || env["HTTP_AUTHORIZATION"].strip.empty?) &&
         env["HTTP_CF_ACCESS_JWT_ASSERTION"] && !env["HTTP_CF_ACCESS_JWT_ASSERTION"].strip.empty?
        env = env.merge("HTTP_AUTHORIZATION" => "Bearer #{env['HTTP_CF_ACCESS_JWT_ASSERTION'].strip}")
      end

      req_path = env["PATH_INFO"].to_s.chomp("/")
      method = env["REQUEST_METHOD"].to_s.upcase
      if req_path == "/sqlql" && %w[POST QUERY].include?(method)
        # Let SQLQL reject disallowed origins and media types before our SSE handler.
        origin = env["HTTP_ORIGIN"].to_s
        if @allowed_origins && !origin.empty? && !@allowed_origins.include?(origin)
          return @sqlql_rack.call(env)
        end
        media_type = env["CONTENT_TYPE"].to_s.partition(";").first.strip.downcase
        if method == "QUERY" && !SQLQL::Adapters::Rack::App::QUERY_MEDIA_TYPES.include?(media_type)
          return @sqlql_rack.call(env)
        end

        raw_body = read_rack_body(env)
        normalized_body, sql_text, why_text = normalize_query_payload(raw_body, media_type)
        env = env.merge("rack.input" => StringIO.new(normalized_body))

        if sql_text && SQLQL::Core::LiveQueryParser.parse(sql_text).live?
          return handle_live_query(env, sql_text, why_text)
        end
      end

      @sqlql_rack.call(env)
    end

    def handle_mcp(env, method)
      unless method == "POST"
        return json_response(405, { "error" => "method not allowed" }, { "allow" => "POST" })
      end

      principal = @authenticator.authenticate_env(env)
      return json_response(401, { "error" => "unauthorized" }) if principal.nil?

      body = read_rack_body(env)
      reply = @mcp_server.handle_json(
        body,
        context: principal.context,
        role: principal.role,
        actor: principal.actor
      )

      return [204, {}, []] if reply.nil?

      [200, { "content-type" => "application/json; charset=utf-8" }, [reply]]
    end

    def handle_static(env, req_path)
      if req_path == "/" || req_path.empty?
        return @static_files.call(env.merge("PATH_INFO" => "/index.html"))
      end

      status, headers, body = @static_files.call(env)
      if status == 200 && req_path.start_with?("/images/")
        headers["cache-control"] = "public, max-age=86400"
      end
      [status, headers, body]
    end

    private

    def handle_live_query(env, sql_text, why_text)
      principal = @authenticator.authenticate_env(env)
      return json_response(401, { "error" => "unauthorized" }) if principal.nil?

      request_id = env["HTTP_X_REQUEST_ID"] || SecureRandom.uuid
      request = SQLQL::Core::QueryRequest.new(
        sql: sql_text,
        context: principal.context,
        role: principal.role,
        actor: principal.actor,
        acting_for: principal.acting_for,
        why: why_text || env["HTTP_X_SQLQL_WHY"],
        request_id: request_id
      )

      queue = Thread::Queue.new
      result = @live_query_manager.subscribe(request) do |update|
        queue << update unless queue.closed?
      end

      unless result.ok?
        return json_response(result.status, { "error" => result.error }, { "x-request-id" => request_id })
      end

      body = HeartbeatStreamBody.new(
        live_query_manager: @live_query_manager,
        subscription: result.subscription,
        queue: queue,
        registry: @stream_registry,
        heartbeat_seconds: @sse_heartbeat_seconds,
        max_events: @sse_max_events
      )

      unless @stream_registry.register(body)
        body.close
        return json_response(503, { "error" => "live stream capacity reached" }, { "retry-after" => "6" })
      end

      [
        200,
        {
          "content-type" => SQLQL::Adapters::Rack::SSE::CONTENT_TYPE_SSE,
          "cache-control" => "no-cache",
          "x-accel-buffering" => "no",
          "x-request-id" => request_id
        },
        body
      ]
    end

    def read_rack_body(env)
      input = env["rack.input"]
      return "" if input.nil?

      input.rewind if input.respond_to?(:rewind)
      input.read.to_s
    end

    # Strip a single trailing semicolon so PostgreSQL CTE subqueries
    # (`SELECT * FROM (<sql>) __sqlql_user_query LIMIT ...`) never raise a syntax error.
    # Multi-statement SQL (e.g. `SELECT 1; SELECT 2;`) still retains its inner `;` and is rejected by SQLQL AST validator.
    def normalize_query_payload(raw_body, content_type)
      if content_type == "application/json"
        parsed = JSON.parse(raw_body)
        if parsed.is_a?(Hash) && parsed["sql"].is_a?(String)
          cleaned = strip_trailing_semicolon(parsed["sql"])
          parsed["sql"] = cleaned
          return [JSON.generate(parsed), cleaned, parsed["why"]]
        end
        [raw_body, nil, nil]
      else
        cleaned = strip_trailing_semicolon(raw_body)
        [cleaned, cleaned, nil]
      end
    rescue JSON::ParserError
      [raw_body, nil, nil]
    end

    def strip_trailing_semicolon(sql)
      sql.to_s.sub(/;\s*\z/, "")
    end

    def json_response(status, payload, extra_headers = {})
      headers = { "content-type" => "application/json; charset=utf-8" }.merge(extra_headers)
      [status, headers, [JSON.generate(payload)]]
    end

    def log_request(env, status, elapsed_ms, body)
      return if @logger.nil?

      entry = {
        level: status >= 500 ? "error" : (status >= 400 ? "warn" : "info"),
        method: env["REQUEST_METHOD"],
        path: env["PATH_INFO"],
        status: status,
        duration_ms: elapsed_ms
      }
      if status >= 400 && body.is_a?(Array) && body.first.is_a?(String)
        entry[:detail] = body.first[0, 240]
      end
      log_line(entry)
    end

    def log_line(entry)
      return if @logger.nil?

      @logger.puts(JSON.generate(entry))
    rescue StandardError
      nil
    end

    def start_cdc_listener!(cdc_url)
      @cdc_thread = Thread.new do
        run_cdc_listener(cdc_url) { |event| @live_query_manager.handle_change(event) }
      rescue StandardError => e
        log_line({ level: "error", component: "cdc", error: "#{e.class}: #{e.message}" })
      end
    end

    # The hooks of a runtime.

    # Answers a SQLQL::Core::Engine that returns `max_rows` rows at most.
    def build_engine(executor:, command_registry:, max_rows:)
      raise NotImplementedError
    end

    # Answers a callable that takes a Rack env and serves a file of `public_dir`.
    def build_static_files(public_dir)
      raise NotImplementedError
    end

    # Listens on `cdc_url` until stop_cdc_listener, and yields each
    # SQLQL::Core::ChangeEvent.
    def run_cdc_listener(cdc_url)
      raise NotImplementedError
    end

    def stop_cdc_listener; end
  end
end
