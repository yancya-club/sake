# frozen_string_literal: true

require "socket"
require "stringio"

module SakeSpinel
  # A small HTTP/1.1 server for a Rack-style app (`call(env)` answers
  # `[status, headers, body]`). It stands in for Puma, which is a C extension
  # gem. One thread serves one connection, and each response closes it; the
  # server sits behind cloudflared, which keeps the connections to the client.
  class HttpServer
    MAX_HEADER_BYTES = 64 * 1024
    MAX_BODY_BYTES = 1024 * 1024
    READ_TIMEOUT_SECONDS = 15

    REASONS = {
      200 => "OK", 204 => "No Content", 304 => "Not Modified", 400 => "Bad Request",
      401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed",
      408 => "Request Timeout", 413 => "Content Too Large", 422 => "Unprocessable Content",
      429 => "Too Many Requests", 431 => "Request Header Fields Too Large",
      500 => "Internal Server Error", 503 => "Service Unavailable"
    }.freeze

    attr_reader :port

    def initialize(app:, host: "127.0.0.1", port: 9292)
      @app = app
      @server = TCPServer.new(host, port)
      @port = @server.addr[1]
      @running = true
    end

    def run
      while @running
        begin
          client = @server.accept
        rescue IOError, SystemCallError
          break
        end
        Thread.new(client) { |io| serve(io) }
      end
    end

    def stop
      @running = false
      @server.close unless @server.closed?
    rescue IOError, SystemCallError
      nil
    end

    private

    def serve(io)
      env = nil
      refusal = catch(:refuse) do
        env = read_request(io)
        nil
      end
      return write_plain(io, refusal[0], refusal[1]) unless refusal.nil?
      return if env.nil?

      status, headers, body = @app.call(env)
      write_response(io, env["REQUEST_METHOD"], status, headers, body)
    rescue IOError, SystemCallError
      nil
    ensure
      begin
        io.close unless io.closed?
      rescue IOError, SystemCallError
        nil
      end
    end

    # Ends the read of a request: `serve` answers `status` with `message`.
    # It is a throw, not an exception class of the server: in a Fluxpinel
    # binary whose native part defines an exception class, the interpreter
    # cannot define one or raise one by its class (see docs/spinel.md).
    def refuse(status, message)
      throw :refuse, [status, message]
    end

    def read_line(io)
      refuse(408, "request timeout") unless io.wait_readable(READ_TIMEOUT_SECONDS)

      line = io.gets("\n", MAX_HEADER_BYTES)
      return nil if line.nil?
      refuse(431, "header too large") unless line.end_with?("\n")

      line.chomp("\n").chomp("\r")
    end

    def read_request(io)
      request_line = read_line(io)
      return nil if request_line.nil? || request_line.empty?

      method, target, version = request_line.split(" ", 3)
      unless !target.nil? && !version.nil? && version.start_with?("HTTP/1.") && target.start_with?("/")
        refuse(400, "bad request line")
      end

      path, query = target.split("?", 2)
      env = {
        "REQUEST_METHOD" => method.upcase,
        "PATH_INFO" => path,
        "QUERY_STRING" => query.to_s,
        "SERVER_PROTOCOL" => version,
        "rack.url_scheme" => "http"
      }

      header_bytes = 0
      loop do
        line = read_line(io)
        refuse(400, "unexpected end of headers") if line.nil?
        break if line.empty?

        header_bytes += line.bytesize
        refuse(431, "header too large") if header_bytes > MAX_HEADER_BYTES

        name, value = line.split(":", 2)
        refuse(400, "bad header") if value.nil? || name.empty?

        key = name.upcase.tr("-", "_")
        key = "HTTP_#{key}" unless key == "CONTENT_TYPE" || key == "CONTENT_LENGTH"
        env[key] = value.strip
      end

      refuse(400, "chunked request bodies are not supported") if env.key?("HTTP_TRANSFER_ENCODING")

      env["rack.input"] = StringIO.new(read_body(io, env["CONTENT_LENGTH"]))
      env
    end

    def read_body(io, content_length)
      return "" if content_length.nil? || content_length.empty?
      refuse(400, "bad content-length") unless /\A[0-9]+\z/.match?(content_length)

      length = content_length.to_i
      refuse(413, "request body too large") if length > MAX_BODY_BYTES

      body = +""
      while body.bytesize < length
        refuse(408, "request timeout") unless io.wait_readable(READ_TIMEOUT_SECONDS)

        chunk = io.readpartial(length - body.bytesize)
        body << chunk
      end
      body.force_encoding("UTF-8")
    rescue EOFError
      refuse(400, "unexpected end of body")
    end

    def write_response(io, method, status, headers, body)
      head = +"HTTP/1.1 #{status} #{REASONS[status] || 'Status'}\r\n"
      headers.each { |name, value| head << "#{name}: #{value}\r\n" }
      head << "connection: close\r\n"

      if body.is_a?(Array)
        payload = body.join
        head << "content-length: #{payload.bytesize}\r\n" unless status == 204 || status == 304
        head << "\r\n"
        io.write(head)
        io.write(payload) unless method == "HEAD" || payload.empty?
      else
        # A stream (SSE): the end of the connection is the end of the body.
        head << "\r\n"
        io.write(head)
        begin
          body.each do |chunk|
            io.write(chunk)
            io.flush
          end
        ensure
          body.close if body.respond_to?(:close)
        end
      end
    end

    def write_plain(io, status, message)
      write_response(io, "GET", status, { "content-type" => "text/plain; charset=utf-8" }, ["#{message}\n"])
    rescue IOError, SystemCallError
      nil
    end
  end
end
