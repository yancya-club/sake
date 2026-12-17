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
    MAX_CONNECTIONS = 256
    HEADER_NAME = /\A[A-Za-z0-9!#$%&'*+.^`|~-]+\z/

    REASONS = {
      200 => "OK", 204 => "No Content", 304 => "Not Modified", 400 => "Bad Request",
      401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed",
      408 => "Request Timeout", 413 => "Content Too Large", 422 => "Unprocessable Content",
      429 => "Too Many Requests", 431 => "Request Header Fields Too Large",
      500 => "Internal Server Error", 503 => "Service Unavailable"
    }.freeze

    attr_reader :port

    # read_timeout: the seconds a client has to send the head of a request,
    # and the same again to send its body.
    def initialize(app:, host: "127.0.0.1", port: 9292, read_timeout: 15)
      @app = app
      @read_timeout = read_timeout
      @connections = 0
      @connections_mutex = Mutex.new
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
        if open_connection
          Thread.new(client) do |io|
            serve(io)
          ensure
            close_connection
          end
        else
          client.close
        end
      end
    end

    def stop
      @running = false
      @server.close unless @server.closed?
    rescue IOError, SystemCallError
      nil
    end

    private

    def open_connection
      @connections_mutex.synchronize do
        return false if @connections >= MAX_CONNECTIONS

        @connections += 1
        true
      end
    end

    def close_connection
      @connections_mutex.synchronize { @connections -= 1 }
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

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
    rescue StandardError
      write_plain(io, 500, "internal server error")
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

    # Reads from `io` until `buffer` holds what `done` asks for. The client
    # has until `deadline` for all of it, however the bytes are spread.
    def fill(io, buffer, deadline, limit, too_large)
      until yield
        refuse(too_large[0], too_large[1]) if buffer.bytesize > limit

        remaining = deadline - now
        refuse(408, "request timeout") if remaining <= 0 || !io.wait_readable(remaining)

        buffer << io.readpartial(16 * 1024)
      end
    end

    def read_request(io)
      buffer = +""
      head_end = nil
      begin
        fill(io, buffer, now + @read_timeout, MAX_HEADER_BYTES, [431, "header too large"]) do
          head_end = buffer.index("\r\n\r\n")
          !head_end.nil?
        end
      rescue EOFError
        return nil if buffer.empty?

        refuse(400, "unexpected end of headers")
      end

      lines = buffer.byteslice(0, head_end).split("\r\n")
      rest = buffer.byteslice(head_end + 4, buffer.bytesize - head_end - 4)

      method, target, version = lines.shift.to_s.split(" ", 3)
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

      lines.each do |line|
        name, value = line.split(":", 2)
        # A name with `_` is refused: in the CGI spelling of the env it would
        # be the same header as the one with `-`.
        refuse(400, "bad header") if value.nil? || !HEADER_NAME.match?(name) || name.include?("_")

        key = name.upcase.tr("-", "_")
        refuse(400, "more than one content-length") if key == "CONTENT_LENGTH" && env.key?(key)

        key = "HTTP_#{key}" unless key == "CONTENT_TYPE" || key == "CONTENT_LENGTH"
        env[key] = value.strip
      end

      refuse(400, "chunked request bodies are not supported") if env.key?("HTTP_TRANSFER_ENCODING")

      env["rack.input"] = StringIO.new(read_body(io, rest, env["CONTENT_LENGTH"]))
      env
    end

    def read_body(io, body, content_length)
      return "" if content_length.nil? || content_length.empty?
      refuse(400, "bad content-length") unless /\A[0-9]+\z/.match?(content_length)

      length = content_length.to_i
      refuse(413, "request body too large") if length > MAX_BODY_BYTES

      fill(io, body, now + @read_timeout, MAX_BODY_BYTES + (16 * 1024), [413, "request body too large"]) do
        body.bytesize >= length
      end
      body.byteslice(0, length).force_encoding("UTF-8")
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
        begin
          io.write(head)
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
