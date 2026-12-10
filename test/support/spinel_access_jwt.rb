# frozen_string_literal: true

# Run by test/spinel_e2e_test.rb on the Fluxpinel binary:
#   build/xpin/fluxpinel test/support/spinel_access_jwt.rb JWKS_FILE TOKEN...
# It builds the authenticator the way bin/sake-spinel.rb does, with the JWKS
# out of a file in place of the fetch, and prints one line for each token.

root = File.expand_path("../..", __dir__)
$LOAD_PATH.unshift(File.join(root, "vendor/sqlql/lib"))

require_relative "../../lib/sake_spinel/application"
require_relative "../../lib/sake_spinel/oidc"

jwks = JSON.parse(File.read(ARGV[0]))
auth = SakeCellar::Authenticator.from_env(
  {
    "CF_ACCESS_TEAM_DOMAIN" => "example.cloudflareaccess.com",
    "CF_ACCESS_AUD" => "sake-aud",
    "SAKE_ADMIN_EMAILS" => "owner@example.com"
  },
  jwks_fetcher: ->(_url) { jwks }
)

ARGV[1..].each do |token|
  principal = auth.authenticate_env({ "HTTP_CF_ACCESS_JWT_ASSERTION" => token })
  puts "#{principal.role} #{principal.actor} #{principal.auth_method}"
end
