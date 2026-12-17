# frozen_string_literal: true

require_relative "aot"
require_relative "fluxpinel_compat" unless defined?(SAKE_FULL_AOT)

require "sqlql/adapters/cdc/pg_notify"

require_relative "../sake_cellar/application"
require_relative "static_files"

module SakeSpinel
  # The application on Fluxpinel. The engine, its SQL parser (libpg_query) and
  # its executor (libpq) are the native part; see lib/sake_spinel/aot.rb.
  class Application < SakeCellar::BaseApplication
    CDC_POLL_SECONDS = 0.5

    private

    def build_engine(executor:, command_registry:, max_rows:)
      SakeSpinel::Native.build_engine(executor, command_registry, max_rows)
    end

    def build_static_files(public_dir)
      StaticFiles.new(public_dir)
    end

    def run_cdc_listener(cdc_url)
      listener = SakeSpinel::Native.build_listener(cdc_url, "sqlql_changes")
      decoder = SQLQL::Adapters::CDC::PgNotify.new(connection: nil)
      @cdc_running = true
      while @cdc_running
        begin
          listener.poll.each do |payload|
            event = decoder.parse_payload(payload)
            yield event unless event.nil?
          end
        rescue SQLQL::Core::ExecutionError => e
          log_line({ level: "error", component: "cdc", error: e.message })
          sleep 5
        end
        sleep CDC_POLL_SECONDS
      end
    ensure
      listener&.close
    end

    def stop_cdc_listener
      @cdc_running = false
    end
  end
end
