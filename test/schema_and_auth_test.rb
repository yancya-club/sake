# frozen_string_literal: true

require_relative "test_helper"

class SchemaAndAuthTest < Test::Unit::TestCase
  def test_schema_hides_confidential_columns_from_anonymous_and_exposes_to_admin
    schema = SakeCellar::Schema.build
    table = schema.fetch_table(:sake_bottles)

    anon_cols = table.visible_columns(role: "anonymous", label_policy: schema.label_policy).map(&:name)
    admin_cols = table.visible_columns(role: "admin", label_policy: schema.label_policy).map(&:name)

    assert_include(anon_cols, "name")
    assert_include(anon_cols, "brewery")
    assert_not_include(anon_cols, "private_notes")
    assert_not_include(anon_cols, "purchase_price_jpy")

    assert_include(admin_cols, "private_notes")
    assert_include(admin_cols, "purchase_price_jpy")
  end

  def test_all_commands_require_admin_role
    commands = SakeCellar::CommandLoader.load_commands(
      commands_dir: File.expand_path("../db/commands", __dir__)
    )

    expected = %w[
      add_sake_bottle
      delete_sake_bottle
      finish_sake_bottle
      log_tasting
      open_sake_bottle
      update_sake_bottle
    ]
    assert_equal(expected, commands.all.map(&:name).sort)

    commands.all.each do |spec|
      assert_false(spec.role_allowed?("anonymous"), "#{spec.name} must forbid anonymous")
      assert_true(spec.role_allowed?("admin"), "#{spec.name} must allow admin")
    end

    assert_true(commands.fetch("delete_sake_bottle").requires_confirmation?)
  end

  def test_authenticator_bearer_token_and_anonymous_fallback
    auth = SakeCellar::Authenticator.new(admin_token: "super-secret-token", admin_actor: "yancya")

    anon = auth.authenticate_env({})
    assert_true(anon.anonymous?)
    assert_equal("anonymous", anon.role)

    admin = auth.authenticate_env({ "HTTP_AUTHORIZATION" => "Bearer super-secret-token" })
    assert_not_nil(admin)
    assert_false(admin.anonymous?)
    assert_equal("admin", admin.role)
    assert_equal("yancya", admin.actor)

    invalid = auth.authenticate_env({ "HTTP_AUTHORIZATION" => "Bearer wrong-token" })
    assert_nil(invalid)
  end

  def test_authenticator_cloudflare_access_jwt
    key = OpenSSL::PKey::RSA.new(2048)
    issuer = "https://example.cloudflareaccess.com"
    fetched = []
    auth = SakeCellar::Authenticator.from_env(
      {
        "CF_ACCESS_TEAM_DOMAIN" => "example.cloudflareaccess.com",
        "CF_ACCESS_AUD" => "sake-aud",
        "SAKE_ADMIN_EMAILS" => "owner@example.com"
      },
      jwks_fetcher: lambda { |url|
        fetched << url
        { "keys" => [rsa_jwk(key, "kid-1")] }
      }
    )
    assert_true(auth.admin_configured?)

    valid = { "iss" => issuer, "aud" => ["sake-aud"], "email" => "owner@example.com" }
    token = access_jwt(key, "kid-1", valid)
    admin = auth.authenticate_env({ "HTTP_CF_ACCESS_JWT_ASSERTION" => token })
    assert_equal("admin", admin.role)
    assert_equal("owner@example.com", admin.actor)
    assert_equal(:cloudflare_access, admin.auth_method)
    assert_equal(["#{issuer}/cdn-cgi/access/certs"], fetched)

    bearer = auth.authenticate_env({ "HTTP_AUTHORIZATION" => "Bearer #{token}" })
    assert_equal("owner@example.com", bearer.actor)

    stranger = access_jwt(key, "kid-1", valid.merge("email" => "other@example.com"))
    assert_true(auth.authenticate_env({ "HTTP_CF_ACCESS_JWT_ASSERTION" => stranger }).anonymous?)
    assert_nil(auth.authenticate_env({ "HTTP_AUTHORIZATION" => "Bearer #{stranger}" }))

    assert_nil(auth.call(access_jwt(key, "kid-1", valid.merge("aud" => ["other-aud"]))))
    assert_nil(auth.call(access_jwt(key, "kid-1", valid.merge("iss" => "https://evil.example"))))
    assert_nil(auth.call(access_jwt(key, "kid-1", valid.merge("exp" => Time.now.to_i - 3600))))
    assert_nil(auth.call(access_jwt(OpenSSL::PKey::RSA.new(2048), "kid-1", valid)))
  end

  def test_cloudflare_access_needs_an_allowlist_of_admin_emails
    key = OpenSSL::PKey::RSA.new(2048)
    auth = SakeCellar::Authenticator.from_env(
      { "CF_ACCESS_TEAM_DOMAIN" => "example.cloudflareaccess.com", "CF_ACCESS_AUD" => "sake-aud" },
      jwks_fetcher: ->(_url) { { "keys" => [rsa_jwk(key, "kid-1")] } }
    )
    token = access_jwt(
      key, "kid-1",
      { "iss" => "https://example.cloudflareaccess.com", "aud" => ["sake-aud"], "email" => "anyone@example.com" }
    )

    assert_false(auth.admin_configured?)
    assert_true(auth.authenticate_env({ "HTTP_CF_ACCESS_JWT_ASSERTION" => token }).anonymous?)
  end

  private

  def base64url(bytes)
    [bytes].pack("m0").tr("+/", "-_").delete("=")
  end

  def rsa_jwk(key, kid)
    {
      "kty" => "RSA", "kid" => kid, "alg" => "RS256",
      "n" => base64url(key.n.to_s(2)), "e" => base64url(key.e.to_s(2))
    }
  end

  def access_jwt(key, kid, claims)
    header = base64url(JSON.generate({ "alg" => "RS256", "kid" => kid, "typ" => "JWT" }))
    payload = base64url(JSON.generate({ "sub" => "user-1", "exp" => Time.now.to_i + 300 }.merge(claims)))
    signature = key.sign(OpenSSL::Digest::SHA256.new, "#{header}.#{payload}")
    "#{header}.#{payload}.#{base64url(signature)}"
  end
end
