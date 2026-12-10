# frozen_string_literal: true

require "json"
require_relative "../../vendor/sqlql/lib/sqlql/core/command"

module SakeSpinel
  # libpq bound through Spinel FFI, with a C adapter for the calls that take
  # arrays (PQexecParams) or that the executor needs in one step.
  module LibPQ
    ffi_lib [
      "/opt/homebrew/opt/postgresql@18/lib/postgresql/libpq.dylib",
      "/opt/homebrew/opt/libpq/lib/libpq.dylib",
      "libpq.so.5",
      "pq"
    ]
    ffi_source <<~C
      #include <stdlib.h>
      #include <string.h>
      /* The declarations of libpq-fe.h that the adapter uses, so the build
         needs the library and no header search path. */
      extern void *PQexecParams(void *conn, const char *command, int nParams, const unsigned int *paramTypes,
                                const char *const *paramValues, const int *paramLengths, const int *paramFormats,
                                int resultFormat);
      extern char *PQresultErrorField(const void *res, int fieldcode);
      extern int PQconsumeInput(void *conn);
      extern void *PQnotifies(void *conn);
      extern void PQfreemem(void *ptr);
      typedef struct { char *relname; int be_pid; char *extra; } sake_pq_notify;
      static __thread char *sake_pq_note = NULL;
      /* The payload of the next notification, or NULL when none waits. */
      const char *sake_pq_next_notify(void *conn) {
        PQconsumeInput(conn);
        sake_pq_notify *n = PQnotifies(conn);
        if (n == NULL) return NULL;
        free(sake_pq_note);
        sake_pq_note = strdup(n->extra != NULL ? n->extra : "");
        PQfreemem(n);
        return sake_pq_note;
      }
      typedef struct { int n; int cap; char **v; } sake_pq_params;
      void *sake_pq_params_new(void) {
        return calloc(1, sizeof(sake_pq_params));
      }
      void sake_pq_params_push(void *h, const char *s, int is_null) {
        sake_pq_params *p = h;
        if (p->n == p->cap) {
          p->cap = p->cap ? p->cap * 2 : 8;
          p->v = realloc(p->v, sizeof(char *) * p->cap);
        }
        p->v[p->n++] = is_null ? NULL : strdup(s);
      }
      void sake_pq_params_free(void *h) {
        sake_pq_params *p = h;
        for (int i = 0; i < p->n; i++) free(p->v[i]);
        free(p->v);
        free(p);
      }
      void *sake_pq_exec_params(void *conn, const char *sql, void *h) {
        sake_pq_params *p = h;
        return PQexecParams(conn, sql, p->n, NULL, (const char *const *)p->v, NULL, NULL, 0);
      }
      const char *sake_pq_error_field(void *res, int field) {
        const char *s = PQresultErrorField(res, field);
        return s != NULL ? s : "";
      }
    C

    CONNECTION_OK = 0
    PGRES_COMMAND_OK = 1
    PGRES_TUPLES_OK = 2
    DIAG_SQLSTATE = 67
    DIAG_MESSAGE_PRIMARY = 77

    # The calls that wait for the server run on another OS thread
    # (`offload: true`), so the one worker serves the other requests meanwhile.
    # Nothing in them depends on the thread, and a Mutex of the executor keeps
    # each connection to one call at a time.
    ffi_func :PQconnectdb, [:str], :ptr, offload: true
    ffi_func :PQstatus, [:ptr], :int
    ffi_func :PQfinish, [:ptr], :void
    ffi_func :PQexec, [:ptr, :str], :ptr, offload: true
    ffi_func :PQresultStatus, [:ptr], :int
    ffi_func :PQntuples, [:ptr], :int
    ffi_func :PQnfields, [:ptr], :int
    ffi_func :PQfname, [:ptr, :int], :str
    ffi_func :PQgetisnull, [:ptr, :int, :int], :int
    ffi_func :PQgetvalue, [:ptr, :int, :int], :str
    ffi_func :PQclear, [:ptr], :void
    ffi_func :sake_pq_params_new, [], :ptr
    ffi_func :sake_pq_params_push, [:ptr, :str, :int], :void
    ffi_func :sake_pq_params_free, [:ptr], :void
    ffi_func :sake_pq_exec_params, [:ptr, :str, :ptr], :ptr, offload: true
    ffi_func :sake_pq_error_field, [:ptr, :int], :str
    ffi_func :sake_pq_next_notify, [:ptr], :str
  end

  # One libpq connection. After a dropped link the call in progress fails, and
  # the next one connects again.
  class PgConnection
    def initialize(url)
      @url = url
      @conn = nil
    end

    def handle
      return @conn unless @conn.nil?

      conn = LibPQ.PQconnectdb(@url)
      if LibPQ.PQstatus(conn) != LibPQ::CONNECTION_OK
        LibPQ.PQfinish(conn)
        raise SQLQL::Core::ExecutionError, "database execution error"
      end
      @conn = conn
    end

    def healthy?
      !@conn.nil? && LibPQ.PQstatus(@conn) == LibPQ::CONNECTION_OK
    end

    def close
      return if @conn.nil?

      LibPQ.PQfinish(@conn)
      @conn = nil
    end

    def command!(sql)
      res = LibPQ.PQexec(handle, sql)
      status = LibPQ.PQresultStatus(res)
      LibPQ.PQclear(res)
      unless status == LibPQ::PGRES_COMMAND_OK || status == LibPQ::PGRES_TUPLES_OK
        raise SQLQL::Core::ExecutionError, "database execution error"
      end
    end

    def rollback_quietly
      return if @conn.nil?

      res = LibPQ.PQexec(@conn, "ROLLBACK")
      LibPQ.PQclear(res)
      close unless healthy?
    end
  end

  # Same contract as SQLQL::Adapters::Pg::Executor: reads run in a READ ONLY
  # transaction on the reader URL and return the JSON_AGG payload; commands call
  # a SECURITY DEFINER function with bound parameters on the writer URL.
  # A Mutex for each connection serializes the threads of the server.
  class PgExecutor
    def initialize(read_url:, write_url:, statement_timeout_ms: 5000)
      @reader = PgConnection.new(read_url)
      @writer = PgConnection.new(write_url)
      @statement_timeout_ms = statement_timeout_ms
      @read_mutex = Mutex.new
      @write_mutex = Mutex.new
    end

    def execute(sql)
      @read_mutex.synchronize { execute_read(sql) }
    end

    def execute_procedure(schema:, function_name:, params: [], correlation_comment: nil)
      @write_mutex.synchronize { call_procedure(schema, function_name, params, correlation_comment) }
    end

    def close
      @read_mutex.synchronize { @reader.close }
      @write_mutex.synchronize { @writer.close }
    end

    private

    def execute_read(sql)
      @reader.close unless @reader.healthy?
      conn = @reader.handle
      @reader.command!("BEGIN")
      begin
        @reader.command!("SET TRANSACTION READ ONLY")
        @reader.command!("SET LOCAL statement_timeout = '#{@statement_timeout_ms}ms'")

        res = LibPQ.PQexec(conn, sql)
        if LibPQ.PQresultStatus(res) != LibPQ::PGRES_TUPLES_OK
          sqlstate = LibPQ.sake_pq_error_field(res, LibPQ::DIAG_SQLSTATE)
          LibPQ.PQclear(res)
          raise SQLQL::Core::ExecutionError, sqlstate == "57014" ? "query timed out" : "database execution error"
        end

        raw = nil
        if LibPQ.PQntuples(res) > 0 && LibPQ.PQgetisnull(res, 0, 0) == 0
          raw = LibPQ.PQgetvalue(res, 0, 0)
        end
        LibPQ.PQclear(res)
        @reader.command!("COMMIT")
      rescue StandardError
        @reader.rollback_quietly
        raise
      end

      return [] if raw.nil? || raw.empty?

      begin
        parsed = JSON.parse(raw)
      rescue JSON::ParserError
        raise SQLQL::Core::ExecutionError, "invalid query result payload"
      end
      parsed.is_a?(Array) ? parsed : [parsed]
    end

    def call_procedure(schema, function_name, params, correlation_comment)
      schema_str = schema.to_s
      func_str = function_name.to_s
      raise ArgumentError, "invalid schema: #{schema_str}" unless identifier?(schema_str)
      raise ArgumentError, "invalid function_name: #{func_str}" unless identifier?(func_str)

      # libpq takes a parameter as a C string, which a NUL would cut short.
      params.each do |param|
        if !param.nil? && param.to_s.include?("\0")
          raise SQLQL::Core::CommandInputError, "an argument holds a NUL character"
        end
      end

      placeholders = []
      i = 1
      while i <= params.length
        placeholders << "$#{i}"
        i += 1
      end
      prefix = correlation_comment.nil? || correlation_comment.empty? ? "" : "#{correlation_comment} "
      sql = "#{prefix}SELECT * FROM \"#{schema_str}\".\"#{func_str}\"(#{placeholders.join(', ')})"

      @writer.close unless @writer.healthy?
      conn = @writer.handle
      rows = []
      domain_error = nil
      @writer.command!("BEGIN")
      begin
        @writer.command!("SET LOCAL statement_timeout = '#{@statement_timeout_ms}ms'")

        bound = LibPQ.sake_pq_params_new
        params.each do |param|
          if param.nil?
            LibPQ.sake_pq_params_push(bound, "", 1)
          else
            LibPQ.sake_pq_params_push(bound, param.to_s, 0)
          end
        end
        res = LibPQ.sake_pq_exec_params(conn, sql, bound)
        LibPQ.sake_pq_params_free(bound)

        if LibPQ.PQresultStatus(res) != LibPQ::PGRES_TUPLES_OK
          sqlstate = LibPQ.sake_pq_error_field(res, LibPQ::DIAG_SQLSTATE)
          primary = LibPQ.sake_pq_error_field(res, LibPQ::DIAG_MESSAGE_PRIMARY)
          LibPQ.PQclear(res)
          if domain_sqlstate?(sqlstate)
            domain_error = primary.strip.empty? ? "command validation failed" : primary
          end
          raise SQLQL::Core::ExecutionError, sqlstate == "57014" ? "command timed out" : "database execution error"
        end

        nfields = LibPQ.PQnfields(res)
        ntuples = LibPQ.PQntuples(res)
        r = 0
        while r < ntuples
          row = {}
          f = 0
          while f < nfields
            row[LibPQ.PQfname(res, f)] = LibPQ.PQgetisnull(res, r, f) == 1 ? nil : LibPQ.PQgetvalue(res, r, f)
            f += 1
          end
          rows << row
          r += 1
        end
        LibPQ.PQclear(res)
        @writer.command!("COMMIT")
      rescue SQLQL::Core::ExecutionError
        @writer.rollback_quietly
        raise SQLQL::Core::CommandInputError, domain_error unless domain_error.nil?

        raise
      rescue StandardError
        @writer.rollback_quietly
        raise
      end

      rows
    end

    def identifier?(value)
      /\A[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(value)
    end

    # PL/pgSQL domain errors raised by CommandDSL `guard` (SQLSTATE P0001..P0099)
    # are safe to show to the caller.
    def domain_sqlstate?(sqlstate)
      /\AP00[0-9][0-9]\z/.match?(sqlstate)
    end
  end
  # LISTEN on one channel. `poll` answers the payloads that arrived since the
  # last call, and does not block.
  class PgListener
    def initialize(url:, channel:)
      raise ArgumentError, "invalid channel: #{channel}" unless /\A[a-zA-Z_][a-zA-Z0-9_]*\z/.match?(channel)

      @connection = PgConnection.new(url)
      @channel = channel
      @listening = false
    end

    def poll
      unless @connection.healthy?
        @connection.close
        @listening = false
      end
      unless @listening
        @connection.command!("LISTEN \"#{@channel}\"")
        @listening = true
      end

      payloads = []
      conn = @connection.handle
      payload = LibPQ.sake_pq_next_notify(conn)
      until payload.nil?
        payloads << payload
        payload = LibPQ.sake_pq_next_notify(conn)
      end
      payloads
    end

    def close
      @connection.close
      @listening = false
    end
  end
end
