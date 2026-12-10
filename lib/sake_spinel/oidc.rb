# frozen_string_literal: true

require "json"
require "openssl"
require "sqlql/adapters/auth/oidc"
require_relative "jwks_fetcher"

# What the Cloudflare Access login needs on Fluxpinel (spinel c37cf0644),
# where two parts of the verifier of SQLQL do not run as they are:
# - Net::HTTP does not open a connection, so SakeSpinel::JwksFetcher fetches
#   the JWKS with curl.
# - OpenSSL::PKey::RSA.new does not read DER; the class takes the modulus and
#   the exponent as bytes. The patch below builds an RSA key that way.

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
