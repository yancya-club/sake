# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:log_tasting) do |c|
  c.description "テイスティングノート・飲用温度・残量を記録する"
  c.schema "app"
  c.allowed_roles %w[admin]

  bottle_id = c.arg :bottle_id, :bigint, description: "対象ボトルID"
  comment = c.arg :comment, :text, description: "テイスティング感想・メモ"
  temperature = c.arg :temperature, :text, required: false, description: "飲用温度（例: 燗 55℃、常温、冷酒）"
  rating = c.arg :rating, :smallint, required: false, description: "評価 (1〜5)"
  remaining_pct = c.arg :remaining_pct, :integer, required: false, description: "更新後の残量 (%)"
  logged_on = c.arg :logged_on, :date, required: false, description: "記録日 (YYYY-MM-DD、省略時は今日)"

  v_exists = c.var :exists, :bigint
  v_result = c.var :result, :jsonb

  c.select_into v_exists, "SELECT id FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_exists} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"
  c.guard "length(btrim(#{comment})) > 0", error: "感想を入力してください", errcode: "P0001"
  c.guard "#{rating} IS NULL OR (#{rating} BETWEEN 1 AND 5)", error: "評価は 1〜5 で指定してください", errcode: "P0002"
  c.guard "#{remaining_pct} IS NULL OR (#{remaining_pct} BETWEEN 0 AND 100)", error: "残量は 0〜100 の範囲で指定してください", errcode: "P0002"

  c.insert_into :tasting_logs do |i|
    i.values({
      bottle_id: bottle_id,
      event_type: c.lit("tasted"),
      temperature: "NULLIF(btrim(#{temperature}), '')",
      rating: rating,
      comment: "btrim(#{comment})",
      logged_on: "COALESCE(#{logged_on}, CURRENT_DATE)"
    })
    i.returning "jsonb_build_object('id', id, 'bottle_id', bottle_id, 'event_type', event_type, 'temperature', temperature, 'rating', rating, 'comment', comment, 'logged_on', logged_on) INTO #{v_result}"
  end

  c.update :sake_bottles do |u|
    u.set({
      remaining_pct: "COALESCE(#{remaining_pct}, remaining_pct)",
      tasting_notes: "btrim(#{comment})",
      updated_at: "NOW()"
    })
    u.where "id = #{bottle_id}"
  end

  c.returns :jsonb
  c.return_expr v_result
end
