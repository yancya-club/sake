# frozen_string_literal: true

port ENV.fetch("PORT", 9292)
environment ENV.fetch("RACK_ENV", "development")

# Keep concurrency modest; our ThreadSafeExecutor synchronizes PG access cleanly,
# and SSE streams can stay open alongside regular HTTP queries.
threads_count = Integer(ENV.fetch("PUMA_THREADS", 4))
threads 1, threads_count
