# frozen_string_literal: true

require "openssl"
require "sqlql"
require "sqlql/adapters/auth/oidc"

module SakeCellar
  # Authenticates admin requests via timing-safe Bearer token or Cloudflare Access OIDC JWT.
  # Requests without credentials fall back to SQLQL::Core::Principal.anonymous (read-only).
  class Authenticator
    # jwks_fetcher: a callable that takes the JWKS URL and returns the parsed JWKS.
    # Without one the verifier of SQLQL fetches the URL with Net::HTTP.
    def self.from_env(env = ENV, jwks_fetcher: nil)
      admin_token = non_empty(env["SAKE_ADMIN_TOKEN"])
      admin_actor = non_empty(env["SAKE_ADMIN_ACTOR"]) || "yancya"
      oidc_verifier = nil

      cf_domain = non_empty(env["CF_ACCESS_TEAM_DOMAIN"])
      cf_aud = non_empty(env["CF_ACCESS_AUD"])
      admin_emails = (env["SAKE_ADMIN_EMAILS"] || "").split(",").map(&:strip).reject(&:empty?)
      # Without an allowlist every user that Cloudflare Access lets through would
      # be an admin, so the login is off unless SAKE_ADMIN_EMAILS names someone.
      if cf_domain && cf_aud && !admin_emails.empty?
        issuer = cf_domain.start_with?("https://") ? cf_domain.chomp("/") : "https://#{cf_domain.chomp('/')}"
        jwks_url = "#{issuer}/cdn-cgi/access/certs"
        trust_policy = SQLQL::Core::TrustPolicy.new(
          rules: [
            SQLQL::Core::TrustRule.new(
              issuer: issuer,
              audience: cf_aud,
              match: { "email" => admin_emails },
              role: "admin",
              actor_claim: "email",
              auth_method: :cloudflare_access
            )
          ]
        )
        # The verifier checks signature and timestamps; issuer, audience and email are matched by the trust rule.
        oidc_verifier = SQLQL::Adapters::Auth::OIDCVerifier.new(
          trust_policy: trust_policy,
          jwks_uri: jwks_fetcher.nil? ? jwks_url : nil,
          jwks_provider: jwks_fetcher.nil? ? nil : -> { jwks_fetcher.call(jwks_url) }
        )
      end

      new(
        admin_token: admin_token,
        admin_actor: admin_actor,
        oidc_verifier: oidc_verifier
      )
    end

    def self.non_empty(str)
      return nil if str.nil?

      trimmed = str.to_s.strip
      trimmed.empty? ? nil : trimmed
    end

    def initialize(admin_token: nil, admin_actor: "yancya", oidc_verifier: nil)
      @admin_token = self.class.non_empty(admin_token)
      @admin_actor = admin_actor
      @oidc_verifier = oidc_verifier
    end

    def admin_configured?
      !@admin_token.nil? || !@oidc_verifier.nil?
    end

    # Called by SQLQL::Adapters::Rack::App with (token, env) when Authorization: Bearer <token> is present.
    def call(token, _env = nil)
      return nil if token.nil? || token.to_s.strip.empty?

      if !@admin_token.nil? && secure_compare(token.to_s, @admin_token)
        return SQLQL::Core::Principal.new(
          actor: @admin_actor,
          role: "admin",
          context: { user: @admin_actor },
          auth_method: :bearer
        )
      end

      verify_oidc(token.to_s)
    end

    # Used by /auth/status, /mcp, and Cloudflare Access header bridging.
    def authenticate_env(env)
      auth_header = env["HTTP_AUTHORIZATION"].to_s.strip
      unless auth_header.empty?
        match = /\ABearer\s+(\S+)\z/i.match(auth_header)
        return nil if match.nil?

        return call(match[1], env)
      end

      cf_jwt = env["HTTP_CF_ACCESS_JWT_ASSERTION"].to_s.strip
      unless cf_jwt.empty?
        principal = verify_oidc(cf_jwt)
        return principal unless principal.nil?
      end

      SQLQL::Core::Principal.anonymous(role: "anonymous")
    end

    private

    def verify_oidc(jwt)
      return nil if @oidc_verifier.nil?

      @oidc_verifier.verify(jwt)
    rescue StandardError
      nil
    end

    def secure_compare(left, right)
      return false unless left.bytesize == right.bytesize

      OpenSSL.fixed_length_secure_compare(left, right)
    rescue StandardError
      false
    end
  end
end
