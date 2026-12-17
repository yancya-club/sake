module Inventory
  LIVE_SQL = "SELECT id, status, remaining_pct, updated_at FROM sake_bottles ORDER BY id EMIT CHANGES"
  COLUMNS = "id, name, kana, brewery, prefecture, municipality, category, brew_year, rice, polishing_ratio, abv, smv, acidity, amino_acidity, yeast, volume_ml, bottled_ym, status, quantity, remaining_pct, location, serving_temp, front_image_path, back_image_path, label_notes, tasting_notes, acquired_on, opened_on, finished_on"
  ORDER = {
    "bottled_desc" => "bottled_ym DESC NULLS LAST, id ASC",
    "smv_desc" => "smv DESC NULLS LAST, id ASC",
    "abv_desc" => "abv DESC NULLS LAST, id ASC",
    "brewery_asc" => "brewery ASC, id ASC"
  }

  def self.literal(value)
    "'" + value.gsub("'", "''") + "'"
  end

  def self.sql(admin, status, brewery, category, search, sort)
    columns = admin ? COLUMNS + ", private_notes, purchase_price_jpy" : COLUMNS
    filters = []
    filters << "status = #{literal(status)}" unless status == "all"
    filters << "brewery = #{literal(brewery)}" unless brewery.empty?
    filters << "category = #{literal(category)}" unless category.empty?
    unless search.empty?
      pattern = literal("%#{search}%")
      filters << "(" + %w[name kana brewery rice label_notes].map { |c| "#{c} ILIKE #{pattern}" }.join(" OR ") + ")"
    end
    where = filters.empty? ? "" : " WHERE " + filters.join(" AND ")
    "SELECT #{columns} FROM sake_bottles#{where} ORDER BY #{ORDER[sort] || 'id ASC'}"
  end
end
