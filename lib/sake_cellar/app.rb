# frozen_string_literal: true

require "rack"
require "sqlql"
require "sqlql/adapters/pg_query/parser"
require "sqlql/adapters/pg/executor"
require "sqlql/adapters/cdc/pg_notify"

require_relative "application"
require_relative "thread_safe_executor"

module SakeCellar
  # The application on CRuby: the `pg` and `pg_query` gems, and Rack::Files.
  class Application < BaseApplication
    def shutdown
      super
      @cdc_conn&.close unless @cdc_conn.nil? || @cdc_conn.finished?
    end

    private

    def build_engine(executor:, command_registry:, max_rows:)
      SQLQL::Core::Engine.new(
        schema: Schema.build,
        parser: SQLQL::Adapters::PgQuery::Parser.new,
        executor: executor,
        command_registry: command_registry,
        max_rows: max_rows
      )
    end

    def build_static_files(public_dir)
      ::Rack::Files.new(public_dir)
    end

    def run_cdc_listener(cdc_url, &on_event)
      @cdc_conn = ::PG.connect(cdc_url)
      @cdc_adapter = SQLQL::Adapters::CDC::PgNotify.new(connection: @cdc_conn)
      @cdc_adapter.start(timeout: 1.0, &on_event)
    end

    def stop_cdc_listener
      @cdc_adapter&.stop
    end
  end
end
