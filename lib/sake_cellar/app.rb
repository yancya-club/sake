# frozen_string_literal: true

require "json"
require "rack"
require "sqlql"
require "sqlql/adapters/pg_query/parser"
require "sqlql/adapters/pg/executor"
require "sqlql/adapters/rack/app"
require "sqlql/adapters/mcp/server"
require "sqlql/adapters/cdc/pg_notify"

require_relative "schema"
require_relative "auth"
require_relative "thread_safe_executor"

module SakeCellar
  class Application
    attr_reader :schema, :command_registry, :engine, :live_query_manager, :mcp_server, :authenticator, :rack_app

    def initialize(
      executor:,
      authenticator:,
      root_dir: File.expand_path("../..", __dir__),
      allowed_origins: nil,
      start_cdc: false,
      cdc_url: nil
    )
      @root_dir = root_dir
      @public_dir = File.join(@root_dir, "public")
      @schema = Schema.build
      @command_registry = Schema.load_commands(commands_dir: File.join(@root_dir, "db/commands"))
      @executor = executor
      @authenticator = authenticator

      @engine = SQLQL::Core::Engine.new(
        schema: @schema,
        parser: SQLQL::Adapters::PgQuery::Parser.new,
        executor: @executor,
        command_registry: @command_registry,
        max_rows: 500
      )

      @live_query_manager = SQLQL::Core::LiveQueryManager.new(engine: @engine)

      @sqlql_rack = SQLQL::Adapters::Rack::App.new(
        engine: @engine,
        path: "/sqlql",
        authenticator: @authenticator,
        allow_anonymous: true,
        default_role: "anonymous",
        allowed_origins: allowed_origins,
        live_query_manager: @live_query_manager
      )

      @mcp_server = SQLQL::Adapters::MCP::Server.new(
        engine: @engine,
        server_name: "sake-yancya-club",
        server_version: "1.0.0"
      )

      @static_files = ::Rack::Files.new(@public_dir)
      @cdc_thread = nil
      @cdc_adapter = nil
      @cdc_conn = nil

      start_cdc_listener!(cdc_url) if start_cdc && cdc_url && !cdc_url.empty?
      @rack_app = build_rack_app
    end

    def call(env)
      @rack_app.call(env)
    end

    def shutdown
      @cdc_adapter&.stop
      @cdc_thread&.join(2)
      @cdc_conn&.close unless @cdc_conn&.finished?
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
      json_response(200, { "status" => "ok", "service" => "sake.yancya.club" })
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

      @sqlql_rack.call(env)
    end

    def handle_mcp(env, method)
      unless method == "POST"
        return json_response(405, { "error" => "method not allowed" }, { "allow" => "POST" })
      end

      principal = @authenticator.authenticate_env(env)
      return json_response(401, { "error" => "unauthorized" }) if principal.nil?

      input = env["rack.input"]
      input.rewind if input.respond_to?(:rewind)
      body = input ? input.read.to_s : ""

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

    def json_response(status, payload, extra_headers = {})
      headers = { "content-type" => "application/json; charset=utf-8" }.merge(extra_headers)
      [status, headers, [JSON.generate(payload)]]
    end

    def start_cdc_listener!(cdc_url)
      @cdc_thread = Thread.new do
        @cdc_conn = ::PG.connect(cdc_url)
        @cdc_adapter = SQLQL::Adapters::CDC::PgNotify.new(connection: @cdc_conn)
        @cdc_adapter.start(timeout: 1.0) do |event|
          @live_query_manager.handle_change(event)
        end
      rescue StandardError => e
        warn "[sake-cellar] CDC listener stopped: #{e.class}: #{e.message}"
      end
    end
  end
end
