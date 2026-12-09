# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:finish_sake_bottle) do |c|
  c.description "日本酒ボトルを飲み切りとして記録する"
  c.schema "app"
  c.allowed_roles %w[admin]

  bottle_id = c.arg :bottle_id, :bigint, description: "対象ボトルID"
  finished_on = c.arg :finished_on, :date, required: false, description: "飲み切り日 (YYYY-MM-DD、省略時は今日)"
  rating = c.arg :rating, :smallint, required: false, description: "総合評価 (1〜5)"
  comment = c.arg :comment, :text, required: false, description: "飲み切り時の感想"

  v_cur_status = c.var :cur_status, :text
  v_finish_date = c.var :finish_date, :date
  v_result = c.var :result, :jsonb

  c.select_into v_cur_status, "SELECT status FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_cur_status} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"
  c.guard "#{rating} IS NULL OR (#{rating} BETWEEN 1 AND 5)", error: "評価は 1〜5 で指定してください", errcode: "P0002"

  c.plpgsql "#{v_finish_date} := COALESCE(#{finished_on}, CURRENT_DATE);"

  c.update :sake_bottles do |u|
    u.set({
      status: c.lit("empty"),
      quantity: "0",
      remaining_pct: "0",
      finished_on: v_finish_date,
      tasting_notes: "CASE WHEN NULLIF(btrim(#{comment}), '') IS NOT NULL THEN btrim(#{comment}) ELSE tasting_notes END",
      updated_at: "NOW()"
    })
    u.where "id = #{bottle_id}"
    u.returning "jsonb_build_object('id', id, 'name', name, 'status', status, 'finished_on', finished_on) INTO #{v_result}"
  end

  c.insert_into :tasting_logs do |i|
    i.values({
      bottle_id: bottle_id,
      event_type: c.lit("finished"),
      rating: rating,
      comment: "COALESCE(NULLIF(btrim(#{comment}), ''), '飲み切りました')",
      logged_on: v_finish_date
    })
  end

  c.returns :jsonb
  c.return_expr v_result
end
