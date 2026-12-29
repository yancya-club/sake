module BottleDetails
  STATUS_LABELS = { "sealed" => "未開栓", "opened" => "開栓済", "empty" => "飲み切り" }
  EVENTS = { "acquired" => "入庫", "opened" => "開栓", "tasted" => "テイスティング", "finished" => "飲み切り", "note" => "メモ" }

  def append(parent, tag, css, text)
    node = JS.document.createElement(tag)
    node.className = css
    node.textContent = text.to_s
    parent.appendChild(node)
    node
  end

  # 用語集に載っている語だけをボタンにして、残りは文字のまま並べる。
  def annotate(node, text)
    node.textContent = ""
    Glossary.segments(text.to_s).each do |part, key|
      if key
        term = append(node, "button", "term", part)
        term.setAttribute("type", "button")
        term.setAttribute("data-term", key)
      else
        node.appendChild(JS.document.createTextNode(part))
      end
    end
    node
  end

  def show_term(term)
    key = term.dataset.term.to_s
    entry = Glossary.entry(key)
    return unless entry
    el("term-title").textContent = entry["title"]
    el("term-reading").textContent = entry["reading"]
    period = key == "BY" ? Glossary.brew_year(term.textContent.to_s, JS.global.brewYearNow(0).to_i) : nil
    el("term-period").textContent = period.to_s
    show("term-period", period)
    el("term-body").textContent = entry["body"]
    source = Glossary::SOURCES[entry["source"]]
    if source
      el("term-source").textContent = source["label"]
      el("term-source").href = source["url"]
    end
    show("term-source-wrap", source)
    JS.global.placeNear(el("term-popover"), term)
  end

  def display_details(b)
    @current = b
    annotate(el("detail-title"), b["name"])
    el("detail-brewery").textContent = [b["brewery"], b["prefecture"], b["municipality"]].compact.join(" / ")
    badges = el("detail-badges")
    badges.textContent = ""
    append(badges, "span", "badge badge-#{b['status']}", STATUS_LABELS[b["status"]])
    annotate(append(badges, "span", "badge badge-by", ""), b["brew_year"]) if b["brew_year"]
    annotate(append(badges, "span", "pill", ""), b["category"]) if b["category"]
    photo(b, b["front_image_path"] ? "front" : "back")
    %w[front back].each { |side| show("photo-#{side}", b["#{side}_image_path"]) }
    specs = el("detail-specs")
    specs.textContent = ""
    pairs = [
      ["原料米", b["rice"]], ["精米歩合", b["polishing_ratio"] && "#{b['polishing_ratio']}%"],
      ["アルコール度数", b["abv"] && "#{b['abv']}%"], ["日本酒度", smv(b["smv"])],
      ["酸度", b["acidity"]], ["アミノ酸度", b["amino_acidity"]], ["使用酵母", b["yeast"]],
      ["容量", "#{b['volume_ml']}ml"], ["製造・出荷年月", b["bottled_ym"]], ["保管場所", b["location"]],
      ["本数 / 残量", "#{b['quantity']}本 / #{b['remaining_pct']}%"], ["おすすめの飲み方", b["serving_temp"]],
      ["入庫日", b["acquired_on"]], ["開栓日", b["opened_on"]], ["飲み切り日", b["finished_on"]]
    ]
    pairs.each do |label, item|
      next if item.to_s.empty?
      pair = append(specs, "div", "spec-item", "")
      annotate(append(pair, "dt", "", ""), label)
      annotate(append(pair, "dd", "", ""), item)
    end
    %w[label tasting].each do |key|
      text = b["#{key}_notes"].to_s
      annotate(el("detail-#{key}-notes"), text)
      show("detail-#{key}-notes-wrap", !text.empty?)
    end
    price = b["purchase_price_jpy"]
    el("detail-price").textContent = @admin && price ? "購入価格: ¥#{price}" : ""
    el("detail-private-notes").textContent = @admin ? b["private_notes"].to_s : ""
    show("detail-confidential-wrap", @admin && (price || b["private_notes"]))
    show("detail-admin-actions", @admin)
    show("btn-action-open", b["status"] == "sealed")
    show("btn-action-finish", b["status"] != "empty")
    logs = el("detail-logs")
    logs.textContent = "読み込み中…"
    sql = "SELECT event_type, temperature, rating, comment, logged_on FROM tasting_logs WHERE bottle_id = #{b['id'].to_i} ORDER BY logged_on DESC, id DESC"
    @client.query(sql, "load tasting logs") do |rows, error, status|
      next unless @current.equal?(b)
      logs.textContent = error || (rows.empty? ? "まだ記録がありません。" : "")
      next if error
      rows.each do |row|
        item = append(logs, "li", "log-item", "")
        stars = row["rating"] && "★" * row["rating"].to_i
        meta = [row["logged_on"], EVENTS[row["event_type"]], row["temperature"], stars]
        append(item, "div", "log-meta", meta.compact.join(" · "))
        append(item, "div", "", row["comment"])
      end
    end
  end

  def photo(b, side)
    image = el("detail-main-photo")
    path = b["#{side}_image_path"]
    image.alt = path ? "#{b['name']} (#{side == 'front' ? '表' : '裏'}ラベル)" : "写真なし"
    path ? image.src = path : image.removeAttribute("src")
    %w[front back].each do |key|
      el("photo-#{key}").className = key == side ? "btn btn-outline" : "btn btn-ghost"
    end
  end

  def open_details(id)
    b = state[:bottles].find { |row| row["id"].to_s == id }
    return unless b
    el("detail-dialog").showModal
    display_details(b)
  end

  def wire_details
    on("detail-dialog", "close") { @current = nil }
    on("detail-dialog") do |event|
      term = event.target.closest(".term")
      show_term(term) if term
    end
    %w[front back].each { |side| on("photo-#{side}") { photo(@current, side) } }
    on("bottle-grid") do |event|
      card = event.target.closest("article")
      open_details(card.dataset.id.to_s) if card
    end
    on("bottle-grid", "keydown") do |event|
      open_details(event.target.dataset.id.to_s) if ["Enter", " "].include?(event.key.to_s)
    end
  end
end
