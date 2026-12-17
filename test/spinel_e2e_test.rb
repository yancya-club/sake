# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "openssl"
require "socket"
require "tmpdir"

# Exercise the HTTP server against a throwaway PostgreSQL cluster.
# SPINEL selects standalone AOT. Otherwise use XPIN or xpin on PATH.
class SpinelE2ETest < Test::Unit::TestCase
  ROOT = File.expand_path("..", __dir__)
  ADMIN_TOKEN = "spinel-e2e-admin-token"

  class << self
    attr_reader :base_uri, :server_log, :server_pid

    def aot?
      ENV.key?("SPINEL")
    end

    def xpin
      @xpin ||= begin
        name = ENV.fetch("XPIN", "xpin")
        out, st = Open3.capture2e("sh", "-c", "command -v #{name}")
        st.success? ? out.strip : nil
      end
    end

    def available?
      ENV["SAKE_SKIP_SPINEL_E2E"] != "1" && (aot? || !xpin.nil?)
    end

    def run!(*cmd, env: {})
      out, st = Open3.capture2e(env, *cmd, chdir: ROOT)
      raise "#{cmd.join(' ')} failed:\n#{out}" unless st.success?

      out
    end

    def startup
      return unless available?

      # A Unix socket path has a short limit, so the cluster is under /tmp.
      @tmp_dir = Dir.mktmpdir("sake-sp-", "/tmp")
      sock_dir = run!("ruby", "script/dev_pg.rb", "start", @tmp_dir).lines.last.strip
      if aot?
        run!("bin/spinel-build", "--aot")
        # No server Ruby sources, gems or interpreter in the deployment directory.
        FileUtils.cp("build/sake-aot", @tmp_dir)
        FileUtils.cp_r("public", @tmp_dir)
      else
        run!("bin/spinel-build", env: { "XPIN" => xpin })
      end

      port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
      @base_uri = URI("http://127.0.0.1:#{port}")
      @server_log = File.join(@tmp_dir, "server.log")
      @server_pid = Process.spawn(
        {
          "SQLQL_READ_URL" => "postgres://sqlql_reader@/sake_test?host=#{sock_dir}",
          "SQLQL_WRITE_URL" => "postgres://sqlql_app@/sake_test?host=#{sock_dir}",
          "SAKE_ADMIN_TOKEN" => ADMIN_TOKEN,
          "SAKE_HTTP_READ_TIMEOUT" => "2",
          "HOST" => "127.0.0.1", "PORT" => port.to_s, "SPINEL_WORKERS" => "1"
        },
        (aot? ? "./sake-aot" : "bin/sake-spinel"), chdir: (aot? ? @tmp_dir : ROOT), out: @server_log, err: @server_log
      )
      wait_until_healthy
    end

    def wait_until_healthy
      50.times do
        return if Net::HTTP.get_response(@base_uri + "/healthz").code == "200"
      rescue SystemCallError
        sleep 0.2
      end
      raise "sake-spinel did not start:\n#{File.read(@server_log)}"
    end

    def shutdown
      return if @tmp_dir.nil?

      unless @server_pid.nil?
        begin
          Process.kill("TERM", @server_pid)
          Process.wait(@server_pid)
        rescue SystemCallError
          nil
        end
      end
      Open3.capture2e("ruby", "script/dev_pg.rb", "stop", @tmp_dir, chdir: ROOT)
      FileUtils.rm_rf(@tmp_dir)
    end
  end

  def setup
    omit("Set SPINEL for AOT or supply xpin for Fluxpinel") unless self.class.available?
  end

  def request(method, path, body: nil, headers: {}, admin: false)
    uri = self.class.base_uri + path
    req = Net::HTTP.const_get(method.capitalize).new(uri)
    headers.each { |k, v| req[k] = v }
    req["authorization"] = "Bearer #{ADMIN_TOKEN}" if admin
    unless body.nil?
      req["content-type"] ||= "application/json"
      req.body = body.is_a?(String) ? body : JSON.generate(body)
    end
    Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
  end

  def query(sql, admin: false)
    res = request("post", "/sqlql", body: { sql: sql, why: "spinel e2e" }, admin: admin)
    [res.code.to_i, JSON.parse(res.body)]
  end

  def command(name, args, admin: true, token: nil)
    body = { args: args, why: "spinel e2e" }
    body[:confirmation_token] = token unless token.nil?
    res = request("post", "/sqlql/commands/#{name}", body: body, admin: admin)
    [res.code.to_i, JSON.parse(res.body)]
  end

  def test_runs_on_spinel
    log = File.read(self.class.server_log)
    assert_match(/sake-spinel \(spinel /, log)
  end

  def test_reads_through_libpg_query_and_libpq
    status, rows = query("SELECT * FROM cellar_summary")
    assert_equal(200, status)
    # 10 seeded bottles; test_delete_needs_the_confirmation_token removes one.
    assert_includes([9, 10], rows[0]["total_bottles"])
    assert_equal(6, rows[0]["brewery_count"])

    status, rows = query("SELECT b.name FROM sake_bottles b WHERE b.id = 2;")
    assert_equal(200, status)
    assert_equal([{ "name" => "七冠馬 純米吟醸 漆黒のS" }], rows)
  end

  def test_label_policy_and_validator_reject_as_on_cruby
    status, body = query("SELECT private_notes FROM sake_bottles")
    assert_equal(403, status)
    assert_match(/private_notes \(confidential\)/, body["error"])

    status, = query("SELECT id, private_notes FROM sake_bottles LIMIT 1", admin: true)
    assert_equal(200, status)

    {
      "SELECT 1; SELECT 2" => /multiple statements/,
      "DELETE FROM sake_bottles" => /only SELECT/,
      "SELECT * FROM pg_user" => /table not allowed: pg_user/,
      "WITH d AS (DELETE FROM sake_bottles RETURNING *) SELECT * FROM d" => /./,
      "SELEC" => /parse error/
    }.each do |sql, message|
      status, body = query(sql)
      assert_equal(400, status, sql)
      assert_match(message, body["error"], sql)
    end
  end

  def test_auth_status
    assert_equal("anonymous", JSON.parse(request("get", "/auth/status").body)["role"])
    assert_equal("admin", JSON.parse(request("get", "/auth/status", admin: true).body)["role"])
    assert_equal("401", request("get", "/auth/status", headers: { "authorization" => "Bearer wrong" }).code)
  end

  def test_funicular_assets
    wasm = request("head", "/vendor/funicular/picoruby.wasm")
    assert_equal("application/wasm", wasm["content-type"])
    assert_equal("text/plain; charset=utf-8", request("head", "/cellar.rb")["content-type"])
  end

  def test_http_query
    uri = self.class.base_uri + "/sqlql"
    req = Net::HTTPGenericRequest.new("QUERY", true, true, uri, "content-type" => "application/json")
    req.body = JSON.generate(sql: "SELECT * FROM cellar_summary;", why: "spinel e2e")
    res = Net::HTTP.start(uri.host, uri.port) { |http| http.request(req) }
    assert_equal("200", res.code, res.body)
    assert_equal(6, JSON.parse(res.body).first["brewery_count"])
  end

  def test_static_files
    res = request("get", "/")
    assert_equal("200", res.code)
    assert_equal("text/html; charset=utf-8", res["content-type"])
    assert_equal(File.binread(File.join(ROOT, "public/index.html")), res.body)

    res = request("get", "/images/sake/homare-ikezuki-yamadanishiki-60-2025by-front.jpg")
    assert_equal("200", res.code)
    assert_equal("image/jpeg", res["content-type"])
    assert_equal("public, max-age=86400", res["cache-control"])
    assert_equal(File.size(File.join(ROOT, "public/images/sake/homare-ikezuki-yamadanishiki-60-2025by-front.jpg")), res.body.bytesize)

    res = request("get", "/app.js", headers: { "if-modified-since" => request("head", "/app.js")["last-modified"] })
    assert_equal("304", res.code)

    assert_equal("404", request("get", "/nope.txt").code)
    assert_equal("405", request("post", "/styles.css", body: "x").code)
  end

  def test_static_files_stay_inside_public
    ["/../Gemfile", "/images/../../Gemfile", "/%2e%2e/Gemfile", "/..%2fGemfile"].each do |path|
      TCPSocket.open(self.class.base_uri.host, self.class.base_uri.port) do |sock|
        sock.write("GET #{path} HTTP/1.1\r\nhost: x\r\n\r\n")
        assert_match(%r{\AHTTP/1.1 404 }, sock.gets, path)
      end
    end
  end

  def test_malformed_requests_get_an_error_and_the_server_stays_up
    {
      "GARBAGE\r\n\r\n" => "400",
      "POST /sqlql HTTP/1.1\r\ncontent-length: 99999999\r\n\r\n" => "413",
      "POST /sqlql HTTP/1.1\r\ncontent-length: abc\r\n\r\n" => "400",
      "POST /sqlql HTTP/1.1\r\ntransfer-encoding: chunked\r\n\r\n" => "400"
    }.each do |raw, status|
      TCPSocket.open(self.class.base_uri.host, self.class.base_uri.port) do |sock|
        sock.write(raw)
        assert_equal(status, sock.gets.to_s.split(" ")[1], raw)
      end
    end
    assert_equal("400", request("post", "/sqlql", body: "{not json").code)
    assert_equal("200", request("get", "/healthz").code)
  end

  def test_commands_write_through_libpq_with_bound_parameters
    status, body = command("open_sake_bottle", { bottle_id: 3 }, admin: false)
    assert_equal(403, status)
    assert_match(/not authorized/, body["error"])

    status, body = command("open_sake_bottle", { bottle_id: 3, comment: "it's 開栓; DROP TABLE x --", temperature: "ぬる燗" })
    assert_equal(200, status, body.inspect)
    assert_equal("opened", JSON.parse(body["result"][0]["cmd_open_sake_bottle"])["status"])

    _, rows = query("SELECT status, remaining_pct, tasting_notes FROM sake_bottles WHERE id = 3")
    assert_equal([{ "status" => "opened", "remaining_pct" => 90, "tasting_notes" => "it's 開栓; DROP TABLE x --" }], rows)

    # A guard of the PL/pgSQL function (SQLSTATE P00xx) reaches the caller.
    status, body = command("open_sake_bottle", { bottle_id: 99_999 })
    assert_equal(400, status)
    assert_equal("指定されたボトルが見つかりません", body["error"])

    status, body = command("open_sake_bottle", { bottle_id: "abc" })
    assert_equal(400, status)
    assert_match(/invalid type for argument 'bottle_id'/, body["error"])

    assert_equal(404, command("no_such_command", {})[0])
  end

  def test_delete_needs_the_confirmation_token
    status, body = command("delete_sake_bottle", { bottle_id: 8 })
    assert_equal(202, status, body.inspect)
    assert_true(body["confirmation_required"])
    assert_equal([{ "n" => 1 }], query("SELECT count(*)::int AS n FROM sake_bottles WHERE id = 8")[1])

    status, body = command("delete_sake_bottle", { bottle_id: 8 }, token: body["confirmation_token"])
    assert_equal(200, status, body.inspect)
    assert_equal([{ "n" => 0 }], query("SELECT count(*)::int AS n FROM sake_bottles WHERE id = 8")[1])
  end

  def test_mcp
    res = request("post", "/mcp", body: { jsonrpc: "2.0", id: 1, method: "tools/list" })
    assert_equal(%w[describe_schema query run_command], JSON.parse(res.body)["result"]["tools"].map { |t| t["name"] })

    res = request("post", "/mcp", body: {
      jsonrpc: "2.0", id: 2, method: "tools/call",
      params: { name: "query", arguments: { sql: "SELECT count(*)::int AS n FROM tasting_logs WHERE id < 0", why: "spinel e2e" } }
    })
    result = JSON.parse(res.body)["result"]
    assert_false(result["isError"])
    assert_equal([{ "n" => 0 }], JSON.parse(result["content"][0]["text"])["rows"])

    res = request("post", "/mcp", body: {
      jsonrpc: "2.0", id: 3, method: "tools/call",
      params: { name: "query", arguments: { sql: "SELECT private_notes FROM sake_bottles", why: "spinel e2e" } }
    })
    assert_true(JSON.parse(res.body)["result"]["isError"])

    assert_equal("405", request("get", "/mcp").code)
  end

  data("POST" => "POST", "QUERY" => "QUERY")
  def test_live_query_streams_a_change_from_listen_notify(method)
    events = Thread::Queue.new
    id = method == "QUERY" ? 6 : 5
    uri = self.class.base_uri + "/sqlql"
    reader = Thread.new do
      Net::HTTP.start(uri.host, uri.port) do |http|
        req = Net::HTTPGenericRequest.new(method, true, true, uri, "content-type" => "application/json")
        req.body = JSON.generate({ sql: "SELECT remaining_pct FROM sake_bottles WHERE id = #{id} EMIT CHANGES", why: "spinel e2e" })
        http.request(req) do |res|
          res.read_body do |chunk|
            chunk.scan(/^event: (\w+)\ndata: (.*)$/) { |name, data| events << [name, JSON.parse(data)] }
          end
        end
      end
    rescue IOError, SystemCallError
      nil
    end

    name, data = events.pop(timeout: 5)
    assert_equal("snapshot", name)
    assert_equal([{ "remaining_pct" => 100 }], data["rows"])

    status, body = command("open_sake_bottle", { bottle_id: id, remaining_pct: 70 })
    assert_equal(200, status, body.inspect)

    name, data = events.pop(timeout: 5)
    assert_equal("update", name)
    assert_equal([{ "remaining_pct" => 70 }], data["rows"])
  ensure
    reader&.kill
  end
  def test_cloudflare_access_jwt
    key = OpenSSL::PKey::RSA.new(2048)
    b64 = ->(bytes) { [bytes].pack("m0").tr("+/", "-_").delete("=") }
    jwt = lambda do |signer, claims|
      header = b64.(JSON.generate({ "alg" => "RS256", "kid" => "kid-1" }))
      payload = b64.(JSON.generate({
        "sub" => "user-1", "exp" => Time.now.to_i + 300, "iss" => "https://example.cloudflareaccess.com",
        "aud" => ["sake-aud"], "email" => "owner@example.com"
      }.merge(claims)))
      "#{header}.#{payload}.#{b64.(signer.sign(OpenSSL::Digest::SHA256.new, "#{header}.#{payload}"))}"
    end

    Dir.mktmpdir do |dir|
      jwks_file = File.join(dir, "jwks.json")
      File.write(jwks_file, JSON.generate({ "keys" => [{
        "kty" => "RSA", "kid" => "kid-1", "alg" => "RS256",
        "n" => b64.(key.n.to_s(2)), "e" => b64.(key.e.to_s(2))
      }] }))
      if self.class.aot?
        binary = File.join(dir, "jwt-test")
        self.class.run!(ENV.fetch("SPINEL"), "--strict-require", "-D", "SAKE_FULL_AOT", "-I", "vendor/sqlql/lib",
                        "test/support/spinel_access_jwt.rb", "-o", binary)
        runner = [binary]
      else
        runner = ["build/xpin/fluxpinel", "test/support/spinel_access_jwt.rb"]
      end
      out = self.class.run!(
        *runner, jwks_file,
        jwt.(key, {}),
        jwt.(key, { "email" => "other@example.com" }),
        jwt.(key, { "aud" => ["other-aud"] }),
        jwt.(key, { "exp" => Time.now.to_i - 3600 }),
        jwt.(OpenSSL::PKey::RSA.new(2048), {}),
        env: { "SPINEL_WORKERS" => "1" }
      )
      assert_equal(
        ["admin owner@example.com cloudflare_access"] + ["anonymous anonymous anonymous"] * 4,
        out.lines.map(&:strip)
      )
    end
  end
  def raw_exchange(deadline: 10)
    TCPSocket.open(self.class.base_uri.host, self.class.base_uri.port) do |sock|
      yield sock
      return "" unless sock.wait_readable(deadline)

      sock.read.to_s
    end
  rescue Errno::ECONNRESET, Errno::EPIPE
    ""
  end

  def test_a_slow_request_ends_at_the_deadline
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    answer = raw_exchange do |sock|
      sock.write("G")
      sleep 1.2
      sock.write("E")
      sleep 1.2
    end
    assert_match(%r{\AHTTP/1\.1 408 }, answer)

    answer = raw_exchange do |sock|
      sock.write("POST /sqlql HTTP/1.1\r\nhost: x\r\ncontent-length: 10\r\n\r\n")
      # Two bytes, 1.2 s apart: each wait is short, the sum is past the deadline.
      2.times do
        sock.write("a")
        sleep 1.2
      end
    end
    assert_match(%r{\AHTTP/1\.1 408 }, answer)
    assert_operator(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 12)
    assert_equal("200", request("get", "/healthz").code)
  end

  def test_conflicting_and_malformed_headers_are_refused
    two_lengths = raw_exchange do |sock|
      sock.write("POST /sqlql HTTP/1.1\r\nhost: x\r\ncontent-length: 2\r\ncontent-length: 4\r\n\r\n{}{}")
    end
    assert_match(%r{\AHTTP/1\.1 400 }, two_lengths)

    underscore = raw_exchange do |sock|
      sock.write("POST /sqlql HTTP/1.1\r\nhost: x\r\ncontent_length: 2\r\n\r\n{}")
    end
    assert_match(%r{\AHTTP/1\.1 400 }, underscore)
  end

  def test_the_server_answers_while_a_query_waits_in_postgresql
    slow = Thread.new { query("SELECT pg_sleep(2) AS s FROM sake_bottles WHERE id = 1") }
    sleep 0.5
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal("200", request("get", "/healthz").code)
    assert_operator(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1.0)
    slow.join
  end

  def test_a_nul_in_a_command_argument_is_refused
    status, body = command("open_sake_bottle", { bottle_id: 4, comment: "before\u0000after" })
    assert_equal(400, status, body.inspect)

    _, rows = query("SELECT status FROM sake_bottles WHERE id = 4")
    assert_equal([{ "status" => "sealed" }], rows)
  end
end
