# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "json"
require "open3"
require "pg"
require "stringio"
require "tmpdir"
require "sqlql/adapters/pg/migrator"
require "sqlql/adapters/pg/command_syncer"

class PostgresE2ETest < Test::Unit::TestCase
  ADMIN_TOKEN = "test-admin-secret-token"

  class << self
    def find_pg_bin(name)
      candidates = [
        "/opt/homebrew/opt/postgresql@18/bin/#{name}",
        "/opt/homebrew/opt/postgresql@17/bin/#{name}",
        "/opt/homebrew/opt/postgresql@16/bin/#{name}",
        "/opt/homebrew/bin/#{name}",
        "/usr/local/bin/#{name}"
      ]
      found = candidates.find { |p| File.executable?(p) }
      return found if found

      out, st = Open3.capture2("which", name)
      st.success? ? out.strip : nil
    end

    def pg_available?
      return false if ENV["SAKE_SKIP_PG_E2E"] == "1"

      !find_pg_bin("initdb").nil? && !find_pg_bin("pg_ctl").nil?
    end

    def startup
      return unless pg_available?

      @root = File.expand_path("..", __dir__)
      @tmp_dir = Dir.mktmpdir("sake-pg-", "/tmp")
      @data_dir = File.join(@tmp_dir, "d")
      @sock_dir = File.join(@tmp_dir, "s")
      @log_file = File.join(@tmp_dir, "postgres.log")
      FileUtils.mkdir_p(@sock_dir)

      _, err, st = Open3.capture3(
        find_pg_bin("initdb"), "-D", @data_dir, "-U", "sqlql_migrator", "--auth=trust", "--no-locale", "-E", "UTF8"
      )
      raise "initdb failed: #{err}" unless st.success?

      opts = "-c listen_addresses='' -c unix_socket_directories='#{@sock_dir}' -c fsync=off -c synchronous_commit=off"
      _, err, st = Open3.capture3(
        find_pg_bin("pg_ctl"), "-D", @data_dir, "-l", @log_file, "-o", opts, "start"
      )
      raise "pg_ctl start failed: #{err}\n#{File.read(@log_file) if File.exist?(@log_file)}" unless st.success?

      super_conn = PG.connect(host: @sock_dir, user: "sqlql_migrator", dbname: "postgres")
      super_conn.exec("CREATE DATABASE sake_test")
      super_conn.close

      @migrator_conn = PG.connect(host: @sock_dir, user: "sqlql_migrator", dbname: "sake_test")
      @migrator_conn.exec(File.read(File.join(@root, "db/init/00_roles.sql")))

      migrator = SQLQL::Adapters::Pg::Migrator.new(
        connection: @migrator_conn,
        migrations_dir: File.join(@root, "db/migrations")
      )
      migrator.migrate

      compiled = Dir.glob(File.join(@root, "db/commands/*.rb")).sort.filter_map do |path|
        res = eval(File.read(path), TOPLEVEL_BINDING, path) # rubocop:disable Security/Eval
        res.is_a?(SQLQL::Core::CommandDSL::CompiledCommand) ? res : nil
      end
      syncer = SQLQL::Adapters::Pg::CommandSyncer.new(
        connection: @migrator_conn,
        owner: "sqlql_writer",
        app_role: "sqlql_app"
      )
      syncer.sync(compiled, prune: true)

      @migrator_conn.exec(File.read(File.join(@root, "db/seeds.sql")))
      # Re-run seeds to assert idempotency
      @migrator_conn.exec(File.read(File.join(@root, "db/seeds.sql")))

      @reader_conn = PG.connect(host: @sock_dir, user: "sqlql_reader", dbname: "sake_test")
      @app_conn = PG.connect(host: @sock_dir, user: "sqlql_app", dbname: "sake_test")
      @cdc_conn = PG.connect(host: @sock_dir, user: "sqlql_reader", dbname: "sake_test")

      raw_executor = SQLQL::Adapters::Pg::Executor.new(
        read_connection: @reader_conn,
        write_connection: @app_conn,
        statement_timeout_ms: 3000
      )
      @app = SakeCellar::Application.new(
        executor: SakeCellar::ThreadSafeExecutor.new(raw_executor),
        authenticator: SakeCellar::Authenticator.new(admin_token: ADMIN_TOKEN, admin_actor: "yancya"),
        root_dir: @root,
        allowed_origins: ["https://sake.yancya.club"],
        start_cdc: false
      )
    end

    def shutdown
      @app&.shutdown
      [@cdc_conn, @reader_conn, @app_conn, @migrator_conn].each { |c| c&.close unless c&.finished? }
      if @data_dir && Dir.exist?(@data_dir)
        pg_ctl = find_pg_bin("pg_ctl")
        Open3.capture3(pg_ctl, "-D", @data_dir, "-m", "immediate", "stop") if pg_ctl
      end
      FileUtils.rm_rf(@tmp_dir) if @tmp_dir && Dir.exist?(@tmp_dir)
    end

    attr_reader :app, :app_conn, :cdc_conn, :sock_dir
  end

  def setup
    omit("Local PostgreSQL initdb/pg_ctl not available") unless self.class.pg_available?
    @app = self.class.app
  end

  def rack_call(method:, path:, body: nil, headers: {})
    env = {
      "REQUEST_METHOD" => method,
      "PATH_INFO" => path,
      "QUERY_STRING" => "",
      "SERVER_NAME" => "sake.yancya.club",
      "SERVER_PORT" => "443",
      "rack.url_scheme" => "https",
      "rack.input" => StringIO.new(body.to_s)
    }
    headers.each do |k, v|
      key = k.upcase.tr("-", "_")
      if key == "CONTENT_TYPE"
        env["CONTENT_TYPE"] = v
      else
        env["HTTP_#{key}"] = v
      end
    end
    status, resp_headers, resp_body = @app.call(env)
    buf = +""
    resp_body.each { |chunk| buf << chunk }
    resp_body.close if resp_body.respond_to?(:close)
    [status, resp_headers, buf]
  end

  def admin_headers
    { "Content-Type" => "application/json", "Authorization" => "Bearer #{ADMIN_TOKEN}" }
  end

  def json_headers
    { "Content-Type" => "application/json" }
  end

  def test_role_separation_forbids_direct_table_writes_from_sqlql_app
    assert_raise(PG::InsufficientPrivilege) do
      self.class.app_conn.exec("UPDATE public.sake_bottles SET status = 'empty'")
    end
  end

  def test_public_read_summary_static_ui_and_confidential_column_protection
    status, _, body = rack_call(method: "GET", path: "/")
    assert_equal(200, status)
    assert_include(body, "sake.yancya.club")

    status, _, _ = rack_call(method: "GET", path: "/images/sake/homare-ikezuki-yamadanishiki-60-2025by-front.jpg")
    assert_equal(200, status)

    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql",
      headers: json_headers,
      body: JSON.generate({ sql: "SELECT * FROM cellar_summary" })
    )
    assert_equal(200, status, body)
    summary = JSON.parse(body).first
    assert_equal(10, summary["total_bottles"])
    assert_equal(10, summary["in_stock_count"])
    assert_equal(10, summary["sealed_count"])
    assert_equal(18_000, summary["total_volume_ml"])
    assert_equal(6, summary["brewery_count"])
    assert_equal(1, summary["prefecture_count"])

    # Anonymous cannot access :confidential columns
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql",
      headers: json_headers,
      body: JSON.generate({ sql: "SELECT id, name, private_notes FROM sake_bottles" })
    )
    assert_equal(403, status, body)

    # Anonymous cannot run write commands
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/add_sake_bottle",
      headers: json_headers,
      body: JSON.generate({ args: { name: "不正登録", brewery: "テスト蔵" } })
    )
    assert_equal(403, status, body)

    # Bad bearer token returns 401
    status, _, _ = rack_call(
      method: "POST",
      path: "/sqlql/commands/add_sake_bottle",
      headers: { "Content-Type" => "application/json", "Authorization" => "Bearer invalid" },
      body: JSON.generate({ args: { name: "不正登録", brewery: "テスト蔵" } })
    )
    assert_equal(401, status)
  end

  def test_admin_full_bottle_lifecycle_with_cdc_and_two_step_delete
    cdc = SQLQL::Adapters::CDC::PgNotify.new(connection: self.class.cdc_conn)
    cdc.ensure_listening!

    live_events = []
    sub_res = @app.live_query_manager.subscribe(
      SQLQL::Core::QueryRequest.new(
        sql: "SELECT id, name, status FROM sake_bottles ORDER BY id EMIT CHANGES",
        role: "anonymous",
        actor: "anonymous"
      )
    ) { |upd| live_events << upd }
    assert_true(sub_res.ok?)
    assert_equal(:snapshot, live_events.first.event_type)

    # 1. Add bottle as admin
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/add_sake_bottle",
      headers: admin_headers,
      body: JSON.generate({
        args: {
          name: "開春 寛文の雫",
          brewery: "若林酒造有限会社",
          prefecture: "島根県",
          municipality: "大田市",
          category: "生酛純米",
          brew_year: "R6BY",
          abv: 15.5,
          private_notes: "松江の酒屋で購入",
          purchase_price_jpy: 3850
        }
      })
    )
    assert_equal(200, status, body)
    created = JSON.parse(body).dig("result", 0, "cmd_add_sake_bottle")
    created = JSON.parse(created) if created.is_a?(String)
    bottle_id = created["id"]
    assert_not_nil(bottle_id)

    # Verify pg_notify CDC event triggers LiveQueryManager update
    evt = cdc.listen_once(timeout: 1.0)
    assert_not_nil(evt)
    assert_equal("sake_bottles", evt.table)
    @app.live_query_manager.handle_change(evt)
    assert_equal(2, live_events.length)
    assert_equal(:update, live_events.last.event_type)

    # 2. Admin can read confidential columns
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql",
      headers: admin_headers,
      body: JSON.generate({ sql: "SELECT id, private_notes, purchase_price_jpy FROM sake_bottles WHERE id = #{bottle_id}" })
    )
    assert_equal(200, status, body)
    row = JSON.parse(body).first
    assert_equal("松江の酒屋で購入", row["private_notes"])
    assert_equal(3850, row["purchase_price_jpy"])

    # 3. Open bottle
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/open_sake_bottle",
      headers: admin_headers,
      body: JSON.generate({
        args: { bottle_id: bottle_id, remaining_pct: 85, temperature: "ぬる燗 45℃", comment: "まろやかな旨味" }
      })
    )
    assert_equal(200, status, body)

    # 4. Log tasting
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/log_tasting",
      headers: admin_headers,
      body: JSON.generate({
        args: { bottle_id: bottle_id, temperature: "上燗 55℃", rating: 5, remaining_pct: 40, comment: "燗冷まし最高" }
      })
    )
    assert_equal(200, status, body)

    # 5. Finish bottle
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/finish_sake_bottle",
      headers: admin_headers,
      body: JSON.generate({
        args: { bottle_id: bottle_id, rating: 5, comment: "完飲！" }
      })
    )
    assert_equal(200, status, body)

    # Verify tasting_logs recorded all 3 events
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql",
      headers: json_headers,
      body: JSON.generate({ sql: "SELECT event_type, rating FROM tasting_logs WHERE bottle_id = #{bottle_id} ORDER BY id ASC" })
    )
    assert_equal(200, status, body)
    logs = JSON.parse(body)
    assert_equal(%w[opened tasted finished], logs.map { |l| l["event_type"] })

    # 6. Two-step confirmation delete
    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/delete_sake_bottle",
      headers: admin_headers,
      body: JSON.generate({ args: { bottle_id: bottle_id } })
    )
    assert_equal(202, status, body)
    challenge = JSON.parse(body)
    assert_true(challenge["confirmation_required"])
    assert_not_nil(challenge["confirmation_token"])

    status, _, body = rack_call(
      method: "POST",
      path: "/sqlql/commands/delete_sake_bottle",
      headers: admin_headers,
      body: JSON.generate({
        args: { bottle_id: bottle_id },
        confirmation_token: challenge["confirmation_token"]
      })
    )
    assert_equal(200, status, body)

    @app.live_query_manager.unsubscribe(sub_res.subscription.id)
  end

  def test_mcp_endpoint_describes_schema_and_queries_cellar
    status, _, body = rack_call(
      method: "POST",
      path: "/mcp",
      headers: json_headers,
      body: JSON.generate({
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: { name: "describe_schema", arguments: {} }
      })
    )
    assert_equal(200, status, body)
    payload = JSON.parse(body)
    text = payload.dig("result", "content", 0, "text")
    assert_include(text, "sake_bottles")
    assert_include(text, "cellar_summary")
    assert_not_include(text, "private_notes")
  end

  data("POST" => "POST", "QUERY" => "QUERY")
  def test_trailing_semicolon_allowed_while_multi_statement_rejected(method)
    status, _, body = rack_call(
      method: method,
      path: "/sqlql",
      headers: json_headers,
      body: JSON.generate({ sql: "SELECT id, name FROM sake_bottles ORDER BY id LIMIT 2;" })
    )
    assert_equal(200, status, body)
    assert_equal(2, JSON.parse(body).length)

    status, _, body = rack_call(
      method: method,
      path: "/sqlql",
      headers: json_headers,
      body: JSON.generate({ sql: "SELECT id FROM sake_bottles; SELECT id FROM tasting_logs;" })
    )
    assert_equal(400, status, body)
  end

  data("QUERY" => "QUERY", "POST" => "POST")
  def test_live_read_respects_allowed_origins(method)
    status, = @app.call(
      "REQUEST_METHOD" => method, "PATH_INFO" => "/sqlql",
      "CONTENT_TYPE" => "application/sql", "HTTP_ORIGIN" => "https://other.example",
      "rack.input" => StringIO.new("SELECT id FROM sake_bottles EMIT CHANGES")
    )
    assert_equal(403, status)
    assert_equal(0, @app.stream_registry.count)
  ensure
    @app.stream_registry.close_all
  end

  def test_query_content_type_and_commands
    sql = "SELECT id FROM sake_bottles EMIT CHANGES"
    status, = @app.call("REQUEST_METHOD" => "QUERY", "PATH_INFO" => "/sqlql", "rack.input" => StringIO.new(sql))
    assert_equal(415, status)
    assert_equal(0, @app.stream_registry.count)
    status, = rack_call(method: "QUERY", path: "/sqlql/commands/add_sake_bottle", headers: admin_headers)
    assert_equal(405, status)
  ensure
    @app.stream_registry.close_all
  end

  def test_live_streams_leave_a_thread_for_http
    subscribe = lambda do
      @app.call({
        "REQUEST_METHOD" => "POST", "PATH_INFO" => "/sqlql",
        "CONTENT_TYPE" => "application/json",
        "rack.input" => StringIO.new(JSON.generate(sql: "SELECT id FROM sake_bottles EMIT CHANGES"))
      })
    end
    limit = Integer(ENV.fetch("PUMA_THREADS", 8)) - 1
    streams = Array.new(limit) do
      status, _, body = subscribe.call
      assert_equal(200, status)
      body
    end
    assert_equal(503, subscribe.call.first)
    assert_equal(limit, @app.stream_registry.count)
    assert_equal(200, rack_call(method: "GET", path: "/healthz").first)
    streams.first.close
    assert_equal(200, subscribe.call.first)
  ensure
    @app.stream_registry.close_all
  end

  data("POST" => "POST", "QUERY" => "QUERY")
  def test_live_sse_heartbeat_and_clean_shutdown_close(method)
    status, headers, body = @app.call({
      "REQUEST_METHOD" => method,
      "PATH_INFO" => "/sqlql",
      "QUERY_STRING" => "",
      "CONTENT_TYPE" => "application/json",
      "rack.input" => StringIO.new(JSON.generate({ sql: "SELECT id FROM sake_bottles ORDER BY id LIMIT 1 EMIT CHANGES;" }))
    })
    assert_equal(200, status)
    assert_include(headers["content-type"], "text/event-stream")
    assert_equal(1, @app.stream_registry.count)

    chunks = []
    reader_thread = Thread.new do
      body.each { |chunk| chunks << chunk }
    end

    # Wait briefly for initial snapshot, then trigger close_all
    deadline = Time.now + 2
    sleep 0.02 until !chunks.empty? || Time.now > deadline
    assert_equal(1, chunks.length)
    assert_include(chunks.first, "event: snapshot")

    @app.stream_registry.close_all
    assert_not_nil(reader_thread.join(2), "SSE stream must exit promptly on close_all")
    assert_equal(0, @app.stream_registry.count)
  end
end
