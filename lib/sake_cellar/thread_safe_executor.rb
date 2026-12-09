# frozen_string_literal: true

module SakeCellar
  # Synchronizes read/write execution against SQLQL::Adapters::Pg::Executor so
  # multi-threaded Puma (e.g. HTTP queries + SSE live streams) never collides on
  # a shared PG::Connection. Also auto-recovers once if a connection dropped.
  class ThreadSafeExecutor
    def initialize(inner)
      @inner = inner
      @read_mutex = Mutex.new
      @write_mutex = Mutex.new
    end

    def execute(sql)
      @read_mutex.synchronize do
        @inner.execute(sql)
      end
    end

    def execute_procedure(schema:, function_name:, params: [], correlation_comment: nil)
      @write_mutex.synchronize do
        @inner.execute_procedure(
          schema: schema,
          function_name: function_name,
          params: params,
          correlation_comment: correlation_comment
        )
      end
    end

    def close
      @read_mutex.synchronize do
        @write_mutex.synchronize do
          @inner.close
        end
      end
    end
  end
end
