class Cellar < Funicular::Component
  include BottleDetails
  include BottleAdmin
  TOKEN = "sake_cellar_admin_token"

  def initialize_state
    { bottles: [] }
  end

  def el(id)
    JS.document.getElementById(id)
  end

  def value(id)
    el(id)[:value].to_s.strip
  end

  def show(id, visible)
    if visible
      el(id).classList.remove("hidden")
    else
      el(id).classList.add("hidden")
    end
  end

  def message(id, text)
    el(id).textContent = text.to_s
    show(id, true)
  end

  def component_mounted
    @status = "all"
    @sequence = @revision = @console_sequence = 0
    @admin = false
    wire_events
    wire_details
    wire_admin
    token = JS.global.sessionStorage.getItem(TOKEN).to_s
    authenticate(token, false)
  rescue => e
    message("empty-state", e.message)
    puts "Mount failed: #{e.message}"
  end

  def each_element(selector, &block)
    nodes = JS.document.querySelectorAll(selector)
    nodes.length.to_i.times { |i| block.call(nodes.item(i)) }
  end

  def on(id, event = "click", &block)
    el(id).addEventListener(event, &block)
  end

  def wire_events
    each_element("[data-close-dialog]") do |btn|
      btn.addEventListener("click") { el(btn.dataset.closeDialog.to_s).close }
    end
    each_element(".tab") do |tab|
      tab.addEventListener("click") do
        each_element(".tab") { |t| t.classList.remove("active") }
        tab.classList.add("active")
        @status = tab.dataset.status.to_s
        load_bottles
      end
    end
    JS.document.addEventListener("search-ready") { load_bottles }
    %w[filter-brewery filter-category sort-select].each { |id| on(id, "change") { load_bottles } }
    on("btn-sql-console") { el("sql-console-panel").classList.toggle("hidden") }
    on("btn-close-console") { show("sql-console-panel", false) }
    each_element(".preset-btn") do |btn|
      btn.addEventListener("click") do
        el("sql-input").value = btn.dataset.sql.to_s
        run_console
      end
    end
    on("btn-run-sql") { run_console }
    on("btn-auth") do
      if @admin
        @client = nil
        @admin = false
        @sequence += 1
        @current = nil
        patch(bottles: [])
        %w[sql-output sql-status detail-price detail-private-notes].each { |id| el(id).textContent = "" }
        %w[sql-input auth-token-input bf-private-notes bf-price].each { |id| el(id).value = "" }
        JS.global.sessionStorage.removeItem(TOKEN)
        JS.global.location.reload
      else
        show("auth-error", false)
        el("auth-token-input").value = ""
        el("auth-dialog").showModal
      end
    end
    on("auth-form", "submit") { authenticate(value("auth-token-input"), true) }
    JS.document.addEventListener("sqlql-change") do
      el("live-badge").classList.add("connected")
      el("live-badge-text").textContent = "LIVE · SSE"
      refresh
    end
    JS.document.addEventListener("sqlql-offline") do
      el("live-badge").classList.remove("connected")
      el("live-badge-text").textContent = "OFFLINE"
    end
  end

  def authenticate(token, login)
    @auth_sequence = (@auth_sequence || 0) + 1
    sequence = @auth_sequence
    client = SQLQLClient.new("/sqlql", token)
    client.request("GET", "/auth/status", nil) do |data, error, status|
      next if sequence != @auth_sequence
      if login && (error || data["role"] != "admin")
        message("auth-error", "トークンまたは管理者権限を確認してください")
        next
      end
      if status == 401 && !token.empty?
        JS.global.sessionStorage.removeItem(TOKEN)
        authenticate("", false)
        next
      end
      if error
        show("loading", false)
        message("empty-state", error)
        next
      end
      if login
        JS.global.sessionStorage.setItem(TOKEN, token)
        el("auth-token-input").value = ""
        el("auth-dialog").close
      end
      @client = client
      @admin = data["role"] == "admin"
      actor = data["actor"]
      show("btn-add-bottle", @admin)
      el("btn-auth").textContent = @admin ? "ログアウト (#{actor})" : "管理者ログイン"
      el("stat-role").textContent = @admin ? "管理者 (#{actor})" : "閲覧（公開）"
      el("stat-role-sub").textContent = @admin ? "SQLQL LabelPolicy: :pii / Commands 有効" : "SQLQL LabelPolicy: :public（読取専用）"
      refresh
      client.subscribe("SELECT id, status, remaining_pct, updated_at FROM sake_bottles ORDER BY id EMIT CHANGES", "live cellar inventory sync")
    end
  end

  def run_console
    return unless @client
    @console_sequence += 1
    sequence = @console_sequence
    client = @client
    sql = value("sql-input")
    if sql.upcase.split(";").last.to_s.split.join(" ").end_with?("EMIT CHANGES")
      message("sql-status", "コンソールでは単発の SELECT を実行してください。")
      return
    end
    message("sql-status", "実行中…")
    client.query(sql, "interactive sqlql console") do |rows, error, status|
      next unless client == @client && sequence == @console_sequence
      message("sql-status", error ? "Error: #{error}" : "#{status} OK · #{rows.length} rows")
      message("sql-output", error || JS.global.prettyRows(JSON.generate(rows)).to_s)
    end
  end

  def liters(ml)
    n = (ml.to_i + 50) / 100
    "#{n / 10}.#{n % 10} L"
  end

  def refresh
    return unless @client
    @revision += 1
    revision = @revision
    load_bottles
    @client.query("SELECT * FROM cellar_summary", "load cellar summary") do |rows, error, status|
      next if error || revision != @revision
      s = rows.first
      el("stat-in-stock").textContent = "#{s['in_stock_count']} 本"
      el("stat-breakdown").textContent = "未開栓 #{s['sealed_count']} / 開栓済 #{s['opened_count']} / 飲み切り #{s['empty_count']}"
      el("stat-remaining-l").textContent = liters(s["estimated_remaining_ml"])
      el("stat-total-l").textContent = "在庫総容量 #{liters(s['total_volume_ml'])}"
      el("stat-breweries").textContent = "#{s['brewery_count']} 蔵"
      el("stat-prefectures").textContent = "#{s['prefecture_count']} 都道府県 · 全 #{s['total_bottles']} 銘柄"
    end
    %w[brewery category].each do |column|
      @client.query("SELECT DISTINCT #{column} FROM sake_bottles ORDER BY #{column}", "load #{column} options") do |rows, error, status|
        next if error || revision != @revision
        select = el("filter-#{column}")
        old = select[:value].to_s
        select.length = 1
        rows.each do |row|
          option = JS.document.createElement("option")
          option.textContent = row[column]
          option.value = row[column]
          select.appendChild(option)
        end
        select.value = old
        if !old.empty? && select.selectedIndex.to_i < 0
          select.selectedIndex = 0
          load_bottles
        end
      end
    end
  end

  def load_bottles
    return unless @client
    @sequence += 1
    sequence = @sequence
    sql = Inventory.sql(@admin, @status, value("filter-brewery"), value("filter-category"), value("search-input"), value("sort-select"))
    @client.query(sql, "list sake bottles") do |rows, error, status|
      next if sequence != @sequence
      show("loading", false)
      if error
        message("empty-state", error)
      else
        patch(bottles: rows)
        if @current
          updated = rows.find { |b| b["id"] == @current["id"] }
          updated ? display_details(updated) : el("detail-dialog").close
        end
        el("empty-state").textContent = "条件に一致する日本酒がありません。"
        show("empty-state", rows.empty?)
      end
    end
  end

  def smv(n)
    n && n.to_f > 0 ? "+#{n}" : n
  end

  def card(b)
    pct = b["remaining_pct"] || 100
    article(class: "bottle-card", key: b["id"].to_s, tabindex: "0", role: "button", "data-id" => b["id"].to_s) do
      div(class: "card-media") do
        if b["front_image_path"]
          img(src: b["front_image_path"], alt: b["name"], loading: "lazy")
        else
          div(class: "card-media-placeholder") { "酒" }
        end
        div(class: "card-overlay-badges") do
          span(class: "badge badge-#{b['status']}") { STATUS_LABELS[b["status"]] }
          span(class: "badge badge-by") { b["brew_year"] } if b["brew_year"]
        end
      end
      div(class: "card-body") do
        div(class: "card-brewery") { [b["brewery"], b["municipality"]].compact.join(" · ") }
        h3(class: "card-title") { b["name"] }
        div(class: "spec-pills") do
          span(class: "pill") { b["category"] } if b["category"]
          span(class: "pill") { "#{b['volume_ml']}ml" }
          span(class: "pill") { "精米 #{b['polishing_ratio']}%" } if b["polishing_ratio"]
          span(class: "pill") { "#{b['abv']}%" } if b["abv"]
          span(class: "pill") { "日本酒度 #{smv(b['smv'])}" } if b["smv"]
          span(class: "pill pill-serving") { b["serving_temp"] } if b["serving_temp"]
        end
        div(class: "card-footer") do
          span { [b["location"], b["bottled_ym"] && "製造 #{b['bottled_ym']}"].compact.join(" · ") }
          span(style: "display:flex;align-items:center;gap:6px") do
            span(class: "remaining-bar") { span(class: "remaining-fill", style: "width:#{pct}%") }
            span { "#{pct}%" }
          end
        end
      end
    end
  end

  def render
    div(class: "bottle-grid") do
      state[:bottles].each { |b| card(b) }
    end
  end
end

Funicular.start(Cellar, container: "bottle-grid")
