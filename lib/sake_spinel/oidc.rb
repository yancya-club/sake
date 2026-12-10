# frozen_string_literal: true

require "json"
require "openssl"
require "sqlql/adapters/auth/oidc"

module SakeSpinel
  # What the Cloudflare Access login needs on Fluxpinel (spinel c37cf0644),
  # where two parts of the verifier of SQLQL do not run as they are:
  # - Net::HTTP does not open a connection, so curl fetches the JWKS.
  # - OpenSSL::PKey::RSA.new does not read DER; the class takes the modulus and
  #   the exponent as bytes. The patch below builds an RSA key that way.
  module Oidc
    CURL = ["curl", "--fail", "--silent", "--show-error", "--max-time", "10", "--proto", "=https"].freeze

    def self.fetch_jwks(url)
      body = IO.popen(CURL + [url], &:read)
      return { "keys" => [] } unless $?.success?

      JSON.parse(body)
    rescue StandardError
      { "keys" => [] }
    end
  end
end

module SQLQL
  module Adapters
    module Auth
      class OIDCVerifier
        alias build_pkey_from_jwk_with_der build_pkey_from_jwk

        def build_pkey_from_jwk(jwk)
          return build_pkey_from_jwk_with_der(jwk) unless jwk["kty"] == "RSA"

          n_bytes = decode_base64url(jwk["n"])
          e_bytes = decode_base64url(jwk["e"])
          return nil if n_bytes.nil? || e_bytes.nil?

          OpenSSL::PKey::RSA.from_public_components(n_bytes, e_bytes)
        end
        private :build_pkey_from_jwk, :build_pkey_from_jwk_with_der
      end
    end
  end
end
