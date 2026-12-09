# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:open_sake_bottle) do |c|
  c.description "日本酒ボトルを開栓し、開栓日と初回テイスティング記録を残す"
  c.schema "app"
  c.allowed_roles %w[admin]

  bottle_id = c.arg :bottle_id, :bigint, description: "対象ボトルID"
  opened_on = c.arg :opened_on, :date, required: false, description: "開栓日 (YYYY-MM-DD、省略時は今日)"
  remaining_pct = c.arg :remaining_pct, :integer, required: false, description: "開栓後の残量 %（既定: 90）"
  temperature = c.arg :temperature, :text, required: false, description: "開栓時の飲用温度（例: ぬる燗 45℃）"
  comment = c.arg :comment, :text, required: false, description: "開栓時のコメント"

  v_cur_status = c.var :cur_status, :text
  v_open_date = c.var :open_date, :date
  v_rem = c.var :rem, :integer
  v_result = c.var :result, :jsonb

  c.select_into v_cur_status, "SELECT status FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_cur_status} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"
  c.guard "#{v_cur_status} <> 'empty'", error: "すでに飲み切り済みのボトルです", errcode: "P0005"
  c.guard "#{remaining_pct} IS NULL OR (#{remaining_pct} BETWEEN 1 AND 100)", error: "残量は 1〜100 の範囲で指定してください", errcode: "P0002"

  c.plpgsql "#{v_open_date} := COALESCE(#{opened_on}, CURRENT_DATE);"
  c.plpgsql "#{v_rem} := COALESCE(#{remaining_pct}, 90);"

  c.update :sake_bottles do |u|
    u.set({
      status: c.lit("opened"),
      opened_on: "COALESCE(opened_on, #{v_open_date})",
      remaining_pct: v_rem,
      tasting_notes: "CASE WHEN NULLIF(btrim(#{comment}), '') IS NOT NULL THEN btrim(#{comment}) ELSE tasting_notes END",
      updated_at: "NOW()"
    })
    u.where "id = #{bottle_id}"
    u.returning "jsonb_build_object('id', id, 'name', name, 'status', status, 'opened_on', opened_on, 'remaining_pct', remaining_pct) INTO #{v_result}"
  end

  c.insert_into :tasting_logs do |i|
    i.values({
      bottle_id: bottle_id,
      event_type: c.lit("opened"),
      temperature: "NULLIF(btrim(#{temperature}), '')",
      comment: "COALESCE(NULLIF(btrim(#{comment}), ''), '開栓しました')",
      logged_on: v_open_date
    })
  end

  c.returns :jsonb
  c.return_expr v_result
end
