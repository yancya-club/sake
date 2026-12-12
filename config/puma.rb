# frozen_string_literal: true

port ENV.fetch("PORT", 9292)
environment ENV.fetch("RACK_ENV", "development")

# Keep concurrency comfortable for HTTP queries + SSE live streams.
threads_count = Integer(ENV.fetch("PUMA_THREADS", 8))
threads 2, threads_count
force_shutdown_after 5

supported_http_methods(Puma::Const::SUPPORTED_HTTP_METHODS + ["QUERY"])
