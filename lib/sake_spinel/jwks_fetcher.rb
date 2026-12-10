# frozen_string_literal: true

require "json"

module SakeSpinel
  # Fetches a JWKS with curl: on Fluxpinel (spinel c37cf0644) Net::HTTP does
  # not open a connection. The verifier of SQLQL keeps what a fetch answers
  # for five minutes, so a fetch that fails answers the keys of the last one
  # that worked, and the login outlives a short outage of the endpoint.
  class JwksFetcher
    MAX_BYTES = 1024 * 1024
    CURL = [
      "curl", "--fail", "--silent", "--show-error", "--proto", "=https",
      "--max-time", "10", "--max-filesize", MAX_BYTES.to_s
    ].freeze

    # runner: takes the URL and answers the body and whether the fetch worked.
    def initialize(runner = nil)
      @runner = runner
      @last = { "keys" => [] }
    end

    def call(url)
      body, ok = @runner.nil? ? curl(url) : @runner.call(url)
      return @last unless ok && body.bytesize <= MAX_BYTES

      jwks = JSON.parse(body)
      return @last unless jwks.is_a?(Hash) && jwks["keys"].is_a?(Array)

      @last = jwks
    rescue StandardError
      @last
    end

    private

    def curl(url)
      body = IO.popen(CURL + [url], &:read)
      [body.to_s, $?.success?]
    end
  end
end
