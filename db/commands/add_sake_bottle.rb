# frozen_string_literal: true

SQLQL::Core::CommandDSL.define(:add_sake_bottle) do |c|
  c.description "地下セラーに新しい日本酒ボトルを登録する"
  c.schema "app"
  c.allowed_roles %w[admin]

  name = c.arg :name, :text, description: "銘柄名"
  brewery = c.arg :brewery, :text, description: "蔵元名"
  slug = c.arg :slug, :text, required: false, description: "URL用スラッグ（省略時は自動生成）"
  kana = c.arg :kana, :text, required: false, description: "ふりがな"
  prefecture = c.arg :prefecture, :text, required: false, description: "都道府県（既定: 島根県）"
  municipality = c.arg :municipality, :text, required: false, description: "市区町村"
  category = c.arg :category, :text, required: false, description: "特定名称・種別（既定: 純米酒）"
  brew_year = c.arg :brew_year, :text, required: false, description: "醸造年度（例: 2025BY, R4BY, 30BY）"
  rice = c.arg :rice, :text, required: false, description: "原料米"
  polishing_ratio = c.arg :polishing_ratio, :integer, required: false, description: "精米歩合 (%)"
  abv = c.arg :abv, :numeric, required: false, description: "アルコール度数 (%)"
  smv = c.arg :smv, :numeric, required: false, description: "日本酒度"
  acidity = c.arg :acidity, :numeric, required: false, description: "酸度"
  amino_acidity = c.arg :amino_acidity, :numeric, required: false, description: "アミノ酸度"
  yeast = c.arg :yeast, :text, required: false, description: "使用酵母"
  volume_ml = c.arg :volume_ml, :integer, required: false, description: "容量 ml（既定: 1800）"
  bottled_ym = c.arg :bottled_ym, :text, required: false, description: "製造・出荷年月 (YYYY-MM)"
  status = c.arg :status, :text, required: false, description: "状態 (sealed / opened / empty)"
  quantity = c.arg :quantity, :integer, required: false, description: "本数（既定: 1）"
  remaining_pct = c.arg :remaining_pct, :integer, required: false, description: "残量 %（既定: 100）"
  location = c.arg :location, :text, required: false, description: "保管場所（既定: 地下セラー）"
  serving_temp = c.arg :serving_temp, :text, required: false, description: "おすすめの飲み方"
  front_image_path = c.arg :front_image_path, :text, required: false, description: "表ラベル画像パス"
  back_image_path = c.arg :back_image_path, :text, required: false, description: "裏ラベル画像パス"
  label_notes = c.arg :label_notes, :text, required: false, description: "ラベル記載の特徴・メモ"
  tasting_notes = c.arg :tasting_notes, :text, required: false, description: "公開テイスティングメモ"
  private_notes = c.arg :private_notes, :text, required: false, description: "管理者専用メモ（購入店等）"
  purchase_price_jpy = c.arg :purchase_price_jpy, :integer, required: false, description: "購入価格（円・管理者専用）"
  acquired_on = c.arg :acquired_on, :date, required: false, description: "入手日 (YYYY-MM-DD)"

  v_slug = c.var :slug, :text
  v_status = c.var :status, :text
  v_result = c.var :result, :jsonb

  c.guard "length(btrim(#{name})) > 0", error: "銘柄名を入力してください", errcode: "P0001"
  c.guard "length(btrim(#{brewery})) > 0", error: "蔵元名を入力してください", errcode: "P0001"

  c.plpgsql "#{v_status} := COALESCE(NULLIF(btrim(#{status}), ''), 'sealed');"
  c.guard "#{v_status} IN ('sealed', 'opened', 'empty')", error: "status は sealed / opened / empty のいずれかを指定してください", errcode: "P0002"
  c.guard "#{remaining_pct} IS NULL OR (#{remaining_pct} BETWEEN 0 AND 100)", error: "残量は 0〜100 の範囲で指定してください", errcode: "P0002"
  c.guard "#{quantity} IS NULL OR #{quantity} >= 0", error: "本数は 0 以上で指定してください", errcode: "P0002"

  c.plpgsql "#{v_slug} := COALESCE(NULLIF(btrim(#{slug}), ''), 'sake-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSMS'));"

  c.insert_into :sake_bottles do |i|
    i.values({
      slug: v_slug,
      name: "btrim(#{name})",
      kana: "NULLIF(btrim(#{kana}), '')",
      brewery: "btrim(#{brewery})",
      prefecture: "COALESCE(NULLIF(btrim(#{prefecture}), ''), '島根県')",
      municipality: "NULLIF(btrim(#{municipality}), '')",
      category: "COALESCE(NULLIF(btrim(#{category}), ''), '純米酒')",
      brew_year: "NULLIF(btrim(#{brew_year}), '')",
      rice: "NULLIF(btrim(#{rice}), '')",
      polishing_ratio: polishing_ratio,
      abv: abv,
      smv: smv,
      acidity: acidity,
      amino_acidity: amino_acidity,
      yeast: "NULLIF(btrim(#{yeast}), '')",
      volume_ml: "COALESCE(#{volume_ml}, 1800)",
      bottled_ym: "NULLIF(btrim(#{bottled_ym}), '')",
      status: v_status,
      quantity: "COALESCE(#{quantity}, CASE WHEN #{v_status} = 'empty' THEN 0 ELSE 1 END)",
      remaining_pct: "COALESCE(#{remaining_pct}, CASE WHEN #{v_status} = 'empty' THEN 0 ELSE 100 END)",
      location: "COALESCE(NULLIF(btrim(#{location}), ''), '地下セラー')",
      serving_temp: "NULLIF(btrim(#{serving_temp}), '')",
      front_image_path: "NULLIF(btrim(#{front_image_path}), '')",
      back_image_path: "NULLIF(btrim(#{back_image_path}), '')",
      label_notes: "NULLIF(btrim(#{label_notes}), '')",
      tasting_notes: "NULLIF(btrim(#{tasting_notes}), '')",
      private_notes: "NULLIF(btrim(#{private_notes}), '')",
      purchase_price_jpy: purchase_price_jpy,
      acquired_on: "COALESCE(#{acquired_on}, CURRENT_DATE)"
    })
    i.returning "jsonb_build_object('id', id, 'slug', slug, 'name', name, 'brewery', brewery, 'status', status) INTO #{v_result}"
  end

  c.returns :jsonb
  c.return_expr v_result
end
