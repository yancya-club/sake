# frozen_string_literal: true

# The native part of the Fluxpinel build (`[fluxpinel] aot` in spin.toml).
# Spinel compiles this file and each file it requires; the interpreter runs
# the rest of the server (HTTP, routing, db/commands/*.rb).

require "json"
require_relative "../../vendor/sqlql/lib/sqlql/core"
require_relative "native"
