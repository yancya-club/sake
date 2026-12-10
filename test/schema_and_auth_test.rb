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
end
