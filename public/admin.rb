module BottleAdmin
  FIELDS = {
    "name" => "name", "kana" => "kana", "brewery" => "brewery", "category" => "category",
    "prefecture" => "prefecture", "municipality" => "municipality", "brew-year" => "brew_year",
    "rice" => "rice", "polishing" => "polishing_ratio", "abv" => "abv", "smv" => "smv",
    "acidity" => "acidity", "yeast" => "yeast", "volume" => "volume_ml", "bottled-ym" => "bottled_ym",
    "location" => "location", "status" => "status", "remaining" => "remaining_pct", "serving" => "serving_temp",
    "label-notes" => "label_notes", "price" => "purchase_price_jpy", "private-notes" => "private_notes"
  }
  ACTIONS = {
    "open" => ["open_sake_bottle", "開栓を記録"],
    "taste" => ["log_tasting", "テイスティング記録を追加"],
    "finish" => ["finish_sake_bottle", "飲み切りにする"],
    "delete" => ["delete_sake_bottle", "完全に削除する"]
  }

  def wire_admin
    on("btn-add-bottle") { edit_bottle(nil) }
    on("btn-action-edit") { edit_bottle(@current) }
    on("bottle-form", "submit") { save_bottle }
    ACTIONS.each_key do |kind|
      on("btn-action-#{kind}") { prepare_action(kind, @current) }
    end
    on("action-form", "submit") { submit_action }
    on("action-dialog", "close") { @confirmation = nil }
  end

  def edit_bottle(b)
    show("bf-error", false)
    el("bottle-form-title").textContent = b ? "編集: #{b['name']}" : "日本酒を追加"
    el("bf-id").value = b ? b["id"].to_s : ""
    defaults = { "category" => "純米酒", "prefecture" => "島根県", "volume_ml" => 1800,
                 "location" => "地下セラー", "status" => "sealed", "remaining_pct" => 100 }
    FIELDS.each do |id, column|
      el("bf-#{id}").value = (b || defaults)[column].to_s
    end
    el("bottle-form-dialog").showModal
  end

  def save_bottle
    args = {}
    FIELDS.each do |id, column|
      item = value("bf-#{id}")
      next if item.empty?
      if %w[polishing volume remaining price].include?(id)
        item = item.to_i
      elsif %w[abv smv acidity].include?(id)
        item = item.to_f
      end
      args[column] = item
    end
    id = value("bf-id")
    args["bottle_id"] = id.to_i unless id.empty?
    save(id.empty? ? "add_sake_bottle" : "update_sake_bottle", args, "bottle-form-dialog", "bf-error", nil)
  end

  def prepare_action(kind, bottle)
    return unless @admin && bottle
    show("detail-error", false)
    @kind = kind
    @target = bottle["id"]
    @confirmation = nil
    el("action-title").textContent = "#{ACTIONS[kind][1]}: #{bottle['name']}"
    el("action-submit").textContent = ACTIONS[kind][1]
    el("action-submit").className = kind == "delete" ? "btn btn-danger" : "btn btn-primary"
    show("action-error", false)
    el("action-form").reset
    show("qa-delete", kind == "delete")
    show("qa-temp-field", kind == "open" || kind == "taste")
    show("qa-rem-field", kind == "open" || kind == "taste")
    show("qa-rating-field", kind == "taste" || kind == "finish")
    show("qa-comment-field", kind != "delete")
    el("qa-comment").required = kind == "taste"
    el("qa-rem").min = kind == "open" ? "1" : "0"
    el("qa-rem").value = kind == "open" ? "90" : bottle["remaining_pct"].to_s
    el("qa-rating").value = kind == "finish" ? "5" : "4"
    if kind == "delete"
      @client.command("delete_sake_bottle", { "bottle_id" => @target }) do |data, error, status|
        next unless @current && @current["id"] == bottle["id"] && @kind == "delete"
        if error || status != 202 || !data["confirmation_required"] || !data["confirmation_token"]
          message("detail-error", error || "削除の確認に失敗しました")
        else
          @confirmation = data["confirmation_token"]
          el("action-dialog").showModal
        end
      end
    else
      el("action-dialog").showModal
    end
  end

  def submit_action
    return if @kind == "delete" && !@confirmation
    args = { "bottle_id" => @target }
    if @kind == "open" || @kind == "taste"
      args["remaining_pct"] = value("qa-rem").to_i unless value("qa-rem").empty?
      args["temperature"] = value("qa-temp") unless value("qa-temp").empty?
    end
    if @kind == "taste" || @kind == "finish"
      args["rating"] = value("qa-rating").to_i unless value("qa-rating").empty?
    end
    args["comment"] = value("qa-comment") unless @kind == "delete" || value("qa-comment").empty?
    save(ACTIONS[@kind][0], args, "action-dialog", "action-error", @confirmation)
  end

  def save(name, args, dialog, error_id, confirmation)
    return if @saving || !@admin
    @saving = true
    show(error_id, false)
    @client.command(name, args, confirmation) do |data, error, status|
      @saving = false
      if error || status == 202
        message(error_id, error || "確認の有効期限が切れました。もう一度お試しください。")
      else
        JS.global.showToast(confirmation ? "ボトルを削除しました" : "記録を保存しました")
        el(dialog).close
        el("detail-dialog").close if confirmation
        refresh
      end
    end
  end
end
