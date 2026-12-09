# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:update_sake_bottle) do |c|
  c.description "登録済み日本酒ボトルの情報を更新する"
  c.schema "app"
  c.allowed_roles %w[admin]

  bottle_id = c.arg :bottle_id, :bigint, description: "対象ボトルID"
  name = c.arg :name, :text, required: false, description: "銘柄名"
  kana = c.arg :kana, :text, required: false, description: "ふりがな"
  brewery = c.arg :brewery, :text, required: false, description: "蔵元名"
  prefecture = c.arg :prefecture, :text, required: false, description: "都道府県"
  municipality = c.arg :municipality, :text, required: false, description: "市区町村"
  category = c.arg :category, :text, required: false, description: "特定名称・種別"
  brew_year = c.arg :brew_year, :text, required: false, description: "醸造年度"
  rice = c.arg :rice, :text, required: false, description: "原料米"
  polishing_ratio = c.arg :polishing_ratio, :integer, required: false, description: "精米歩合 (%)"
  abv = c.arg :abv, :numeric, required: false, description: "アルコール度数 (%)"
  smv = c.arg :smv, :numeric, required: false, description: "日本酒度"
  acidity = c.arg :acidity, :numeric, required: false, description: "酸度"
  amino_acidity = c.arg :amino_acidity, :numeric, required: false, description: "アミノ酸度"
  yeast = c.arg :yeast, :text, required: false, description: "使用酵母"
  volume_ml = c.arg :volume_ml, :integer, required: false, description: "容量 (ml)"
  bottled_ym = c.arg :bottled_ym, :text, required: false, description: "製造・出荷年月 (YYYY-MM)"
  status = c.arg :status, :text, required: false, description: "状態 (sealed / opened / empty)"
  quantity = c.arg :quantity, :integer, required: false, description: "本数"
  remaining_pct = c.arg :remaining_pct, :integer, required: false, description: "残量 (%)"
  location = c.arg :location, :text, required: false, description: "保管場所"
  serving_temp = c.arg :serving_temp, :text, required: false, description: "おすすめの飲み方"
  label_notes = c.arg :label_notes, :text, required: false, description: "ラベル記載の特徴・メモ"
  tasting_notes = c.arg :tasting_notes, :text, required: false, description: "公開テイスティングメモ"
  private_notes = c.arg :private_notes, :text, required: false, description: "管理者専用メモ"
  purchase_price_jpy = c.arg :purchase_price_jpy, :integer, required: false, description: "購入価格（円）"

  v_exists = c.var :exists, :bigint
  v_result = c.var :result, :jsonb

  c.select_into v_exists, "SELECT id FROM public.sake_bottles WHERE id = #{bottle_id} FOR UPDATE"
  c.guard "#{v_exists} IS NOT NULL", error: "指定されたボトルが見つかりません", errcode: "P0004"
  c.guard "#{status} IS NULL OR #{status} IN ('sealed', 'opened', 'empty')", error: "status は sealed / opened / empty を指定してください", errcode: "P0002"
  c.guard "#{remaining_pct} IS NULL OR (#{remaining_pct} BETWEEN 0 AND 100)", error: "残量は 0〜100 の範囲で指定してください", errcode: "P0002"
  c.guard "#{quantity} IS NULL OR #{quantity} >= 0", error: "本数は 0 以上で指定してください", errcode: "P0002"

  c.update :sake_bottles do |u|
    u.set({
      name: "COALESCE(NULLIF(btrim(#{name}), ''), name)",
      kana: "COALESCE(#{kana}, kana)",
      brewery: "COALESCE(NULLIF(btrim(#{brewery}), ''), brewery)",
      prefecture: "COALESCE(NULLIF(btrim(#{prefecture}), ''), prefecture)",
      municipality: "COALESCE(#{municipality}, municipality)",
      category: "COALESCE(NULLIF(btrim(#{category}), ''), category)",
      brew_year: "COALESCE(#{brew_year}, brew_year)",
      rice: "COALESCE(#{rice}, rice)",
      polishing_ratio: "COALESCE(#{polishing_ratio}, polishing_ratio)",
      abv: "COALESCE(#{abv}, abv)",
      smv: "COALESCE(#{smv}, smv)",
      acidity: "COALESCE(#{acidity}, acidity)",
      amino_acidity: "COALESCE(#{amino_acidity}, amino_acidity)",
      yeast: "COALESCE(#{yeast}, yeast)",
      volume_ml: "COALESCE(#{volume_ml}, volume_ml)",
      bottled_ym: "COALESCE(#{bottled_ym}, bottled_ym)",
      status: "COALESCE(#{status}, status)",
      quantity: "COALESCE(#{quantity}, quantity)",
      remaining_pct: "COALESCE(#{remaining_pct}, remaining_pct)",
      location: "COALESCE(NULLIF(btrim(#{location}), ''), location)",
      serving_temp: "COALESCE(#{serving_temp}, serving_temp)",
      label_notes: "COALESCE(#{label_notes}, label_notes)",
      tasting_notes: "COALESCE(#{tasting_notes}, tasting_notes)",
      private_notes: "COALESCE(#{private_notes}, private_notes)",
      purchase_price_jpy: "COALESCE(#{purchase_price_jpy}, purchase_price_jpy)",
      updated_at: "NOW()"
    })
    u.where "id = #{bottle_id}"
    u.returning "jsonb_build_object('id', id, 'slug', slug, 'name', name, 'status', status, 'remaining_pct', remaining_pct, 'quantity', quantity) INTO #{v_result}"
  end

  c.returns :jsonb
  c.return_expr v_result
end
