# frozen_string_literal: true

require_relative "test_helper"
require_relative "../public/inventory"

class SharedInventoryTest < Test::Unit::TestCase
  class CountingExecutor
    attr_reader :reads
    attr_accessor :remaining

    def initialize
      @reads = 0
      @remaining = 80
    end

    def execute(_sql)
      @reads += 1
      [{ "id" => 42, "remaining_pct" => @remaining }]
    end
  end

  def test_inventory_refreshes_once_per_principal_and_keeps_other_queries_independent
    executor = CountingExecutor.new
    app = SakeCellar::Application.new(executor: executor, authenticator: SakeCellar::Authenticator.new)
    manager = app.live_query_manager
    other = "SELECT id FROM sake_bottles ORDER BY id EMIT CHANGES"
    [Inventory::LIVE_SQL, Inventory::LIVE_SQL, Inventory::LIVE_SQL, other, other].each_with_index do |sql, i|
      request = SQLQL::Core::QueryRequest.new(
        sql: sql, role: i == 2 ? "admin" : "anonymous", request_id: i.to_s, why: "live cellar inventory sync"
      )
      assert_true(manager.subscribe(request).ok?)
    end
    assert_equal(5, executor.reads)
    executor.remaining = 50
    updates = manager.handle_change(SQLQL::Core::ChangeEvent.new(table: "sake_bottles", operation: :update))
    assert_equal(5, updates.size)
    assert_equal(4, executor.reads - 5)
  ensure
    app&.shutdown
  end
end
