# frozen_string_literal: true

require_relative "test_helper"
require_relative "../public/inventory"

class InventoryTest < Test::Unit::TestCase
  def test_only_admin_requests_private_columns
    public_sql = Inventory.sql(false, "all", "", "", "", "")
    admin_sql = Inventory.sql(true, "all", "", "", "", "")
    %w[private_notes purchase_price_jpy].each do |column|
      assert_not_include(public_sql, column)
      assert_include(admin_sql, column)
    end
  end

  def test_quotes_and_sort_allowlist
    sql = Inventory.sql(false, "opened", "O'Hara", "純米", "a'b", "unknown")
    assert_include(sql, "status = 'opened' AND brewery = 'O''Hara' AND category = '純米'")
    assert_include(sql, "name ILIKE '%a''b%'")
    assert_match(/ORDER BY id ASC\z/, sql)
  end
end
