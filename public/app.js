(() => {
  const TOKEN_KEY = "sake_cellar_admin_token";

  const state = {
    token: sessionStorage.getItem(TOKEN_KEY) || "",
    role: "anonymous",
    actor: "anonymous",
    bottles: [],
    currentBottle: null,
    filters: {
      status: "all",
      search: "",
      brewery: "",
      category: "",
      sort: "id_asc",
    },
    sseAbort: null,
    consoleAbort: null,
  };

  const STATUS_LABELS = {
    sealed: "未開栓",
    opened: "開栓済",
    empty: "飲み切り",
  };

  const EVENT_LABELS = {
    acquired: "入庫",
    opened: "開栓",
    tasted: "テイスティング",
    finished: "飲み切り",
    note: "メモ",
  };

  const PUBLIC_COLUMNS = [
    "id", "slug", "name", "kana", "brewery", "prefecture", "municipality",
    "category", "brew_year", "rice", "polishing_ratio", "abv", "smv",
    "acidity", "amino_acidity", "yeast", "volume_ml", "bottled_ym",
    "status", "quantity", "remaining_pct", "location", "serving_temp",
    "front_image_path", "back_image_path", "label_notes", "tasting_notes",
    "acquired_on", "opened_on", "finished_on", "created_at", "updated_at",
  ];

  const ADMIN_COLUMNS = [...PUBLIC_COLUMNS, "private_notes", "purchase_price_jpy"];

  const $ = (id) => document.getElementById(id);

  function authHeaders() {
    const headers = { "Content-Type": "application/json" };
    if (state.token) {
      headers["Authorization"] = `Bearer ${state.token}`;
    }
    return headers;
  }

  function escapeSqlLiteral(str) {
    return `'${String(str).replace(/'/g, "''")}'`;
  }

  function escapeHtml(str) {
    if (str === null || str === undefined) return "";
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

  function showToast(msg) {
    const el = $("toast");
    el.textContent = msg;
    el.classList.remove("hidden");
    clearTimeout(showToast._t);
    showToast._t = setTimeout(() => el.classList.add("hidden"), 3200);
  }

  async function sqlqlQuery(sql, why = "sake cellar UI", signal) {
    const cleanedSql = String(sql || "").trim().replace(/;\s*$/, "");
    const res = await fetch("/sqlql", {
      method: "POST",
      headers: authHeaders(),
      signal,
      body: JSON.stringify({ sql: cleanedSql, why }),
    });
    const data = await res.json();
    if (!res.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    return data;
  }

  async function sqlqlCommand(name, args, confirmationToken = null) {
    const body = { args, why: `sake cellar admin UI: ${name}` };
    if (confirmationToken) body.confirmation_token = confirmationToken;

    const res = await fetch(`/sqlql/commands/${encodeURIComponent(name)}`, {
      method: "POST",
      headers: authHeaders(),
      body: JSON.stringify(body),
    });
    const data = await res.json();
    if (res.status === 202 && data.confirmation_required) {
      return { confirmation_required: true, ...data };
    }
    if (!res.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    return data;
  }

  async function refreshAuthStatus() {
    try {
      const res = await fetch("/auth/status", { headers: authHeaders() });
      if (res.status === 401) {
        state.token = "";
        sessionStorage.removeItem(TOKEN_KEY);
        state.role = "anonymous";
        state.actor = "anonymous";
      } else {
        const data = await res.json();
        state.role = data.role || "anonymous";
        state.actor = data.actor || "anonymous";
      }
    } catch {
      state.role = "anonymous";
      state.actor = "anonymous";
    }
    updateAuthUI();
  }

  function updateAuthUI() {
    const isAdmin = state.role === "admin";
    $("btn-add-bottle").classList.toggle("hidden", !isAdmin);
    $("btn-auth").textContent = isAdmin ? `ログアウト (${state.actor})` : "管理者ログイン";
    $("stat-role").textContent = isAdmin ? `管理者 (${state.actor})` : "閲覧（公開）";
    $("stat-role-sub").textContent = isAdmin
      ? "SQLQL LabelPolicy: :pii / Commands 有効"
      : "SQLQL LabelPolicy: :public（読取専用）";
  }

  async function loadSummary() {
    const rows = await sqlqlQuery("SELECT * FROM cellar_summary", "load cellar summary");
    const s = rows[0] || {};
    $("stat-in-stock").textContent = `${s.in_stock_count ?? 0} 本`;
    $("stat-breakdown").textContent = `未開栓 ${s.sealed_count ?? 0} / 開栓済 ${s.opened_count ?? 0} / 飲み切り ${s.empty_count ?? 0}`;
    const remL = ((s.estimated_remaining_ml ?? 0) / 1000).toFixed(1);
    const totL = ((s.total_volume_ml ?? 0) / 1000).toFixed(1);
    $("stat-remaining-l").textContent = `${remL} L`;
    $("stat-total-l").textContent = `在庫総容量 ${totL} L`;
    $("stat-breweries").textContent = `${s.brewery_count ?? 0} 蔵`;
    $("stat-prefectures").textContent = `${s.prefecture_count ?? 0} 都道府県 · 全 ${s.total_bottles ?? 0} 銘柄`;
  }

  function buildBottlesQuery() {
    const cols = (state.role === "admin" ? ADMIN_COLUMNS : PUBLIC_COLUMNS).join(", ");
    const conditions = [];

    if (state.filters.status !== "all") {
      conditions.push(`status = ${escapeSqlLiteral(state.filters.status)}`);
    }
    if (state.filters.brewery) {
      conditions.push(`brewery = ${escapeSqlLiteral(state.filters.brewery)}`);
    }
    if (state.filters.category) {
      conditions.push(`category = ${escapeSqlLiteral(state.filters.category)}`);
    }
    if (state.filters.search.trim()) {
      const pat = escapeSqlLiteral(`%${state.filters.search.trim()}%`);
      conditions.push(
        `(name ILIKE ${pat} OR COALESCE(kana, '') ILIKE ${pat} OR brewery ILIKE ${pat} OR COALESCE(rice, '') ILIKE ${pat} OR COALESCE(label_notes, '') ILIKE ${pat})`
      );
    }

    const where = conditions.length ? `WHERE ${conditions.join(" AND ")}` : "";
    const orderMap = {
      id_asc: "id ASC",
      bottled_desc: "bottled_ym DESC NULLS LAST, id ASC",
      smv_desc: "smv DESC NULLS LAST, id ASC",
      abv_desc: "abv DESC NULLS LAST, id ASC",
      brewery_asc: "brewery ASC, id ASC",
    };
    const orderBy = orderMap[state.filters.sort] || "id ASC";
    return `SELECT ${cols} FROM sake_bottles ${where} ORDER BY ${orderBy}`;
  }

  async function loadFilterOptions() {
    const [breweries, categories] = await Promise.all([
      sqlqlQuery("SELECT DISTINCT brewery FROM sake_bottles ORDER BY brewery ASC", "load breweries"),
      sqlqlQuery("SELECT DISTINCT category FROM sake_bottles ORDER BY category ASC", "load categories"),
    ]);

    const bSel = $("filter-brewery");
    const curB = bSel.value;
    bSel.innerHTML = `<option value="">すべての蔵元</option>` +
      breweries.map((r) => `<option value="${escapeHtml(r.brewery)}">${escapeHtml(r.brewery)}</option>`).join("");
    bSel.value = curB;

    const cSel = $("filter-category");
    const curC = cSel.value;
    cSel.innerHTML = `<option value="">すべての種別</option>` +
      categories.map((r) => `<option value="${escapeHtml(r.category)}">${escapeHtml(r.category)}</option>`).join("");
    cSel.value = curC;
  }

  async function loadBottles() {
    const token = state.token;
    const rows = await sqlqlQuery(buildBottlesQuery(), "list sake bottles");
    if (token !== state.token) return;
    state.bottles = rows;
    renderBottleGrid(rows);
  }

  function formatSmv(v) {
    if (v === null || v === undefined || v === "") return null;
    const n = Number(v);
    if (Number.isNaN(n)) return null;
    return n > 0 ? `+${n}` : `${n}`;
  }

  function renderBottleGrid(bottles) {
    const grid = $("bottle-grid");
    const empty = $("empty-state");

    if (!bottles.length) {
      grid.innerHTML = "";
      empty.classList.remove("hidden");
      return;
    }
    empty.classList.add("hidden");

    grid.innerHTML = bottles.map((b) => {
      const statusLabel = STATUS_LABELS[b.status] || b.status;
      const smv = formatSmv(b.smv);
      const pills = [
        b.category,
        b.volume_ml ? `${b.volume_ml}ml` : null,
        b.polishing_ratio ? `精米 ${b.polishing_ratio}%` : null,
        b.abv ? `${b.abv}%` : null,
        smv ? `日本酒度 ${smv}` : null,
      ].filter(Boolean);

      const mediaHtml = b.front_image_path
        ? `<img src="${escapeHtml(b.front_image_path)}" alt="${escapeHtml(b.name)}" loading="lazy" />`
        : `<div class="card-media-placeholder">酒</div>`;

      return `
        <article class="bottle-card" data-id="${b.id}" tabindex="0">
          <div class="card-media">
            ${mediaHtml}
            <div class="card-overlay-badges">
              <span class="badge badge-${escapeHtml(b.status)}">${escapeHtml(statusLabel)}</span>
              ${b.brew_year ? `<span class="badge badge-by">${escapeHtml(b.brew_year)}</span>` : ""}
            </div>
          </div>
          <div class="card-body">
            <div class="card-brewery">${escapeHtml(b.brewery)}${b.municipality ? ` · ${escapeHtml(b.municipality)}` : ""}</div>
            <h3 class="card-title">${escapeHtml(b.name)}</h3>
            <div class="spec-pills">
              ${pills.map((p) => `<span class="pill">${escapeHtml(p)}</span>`).join("")}
              ${b.serving_temp ? `<span class="pill pill-serving">${escapeHtml(b.serving_temp)}</span>` : ""}
            </div>
            <div class="card-footer">
              <span>${escapeHtml(b.location || "地下セラー")}${b.bottled_ym ? ` · 製造 ${escapeHtml(b.bottled_ym)}` : ""}</span>
              <span style="display:flex;align-items:center;gap:6px;">
                <span class="remaining-bar"><span class="remaining-fill" style="width:${Number(b.remaining_pct ?? 100)}%"></span></span>
                <span>${Number(b.remaining_pct ?? 100)}%</span>
              </span>
            </div>
          </div>
        </article>
      `;
    }).join("");

    grid.querySelectorAll(".bottle-card").forEach((card) => {
      const open = () => {
        const id = Number(card.dataset.id);
        const bottle = state.bottles.find((x) => Number(x.id) === id);
        if (bottle) openDetailModal(bottle);
      };
      card.addEventListener("click", open);
      card.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          open();
        }
      });
    });
  }

  async function openDetailModal(bottle) {
    state.currentBottle = bottle;
    const dlg = $("detail-dialog");

    $("detail-badges").innerHTML = [
      `<span class="badge badge-${escapeHtml(bottle.status)}">${escapeHtml(STATUS_LABELS[bottle.status] || bottle.status)}</span>`,
      bottle.brew_year ? `<span class="badge badge-by">${escapeHtml(bottle.brew_year)}</span>` : "",
      `<span class="pill">${escapeHtml(bottle.category || "日本酒")}</span>`,
    ].join("");

    $("detail-title").textContent = bottle.name;
    $("detail-brewery").textContent = [bottle.brewery, bottle.prefecture, bottle.municipality].filter(Boolean).join(" / ");

    // Photos switcher
    const mainPhoto = $("detail-main-photo");
    const switcher = $("detail-photo-switcher");
    const photos = [];
    if (bottle.front_image_path) photos.push({ label: "表ラベル", src: bottle.front_image_path });
    if (bottle.back_image_path) photos.push({ label: "裏ラベル", src: bottle.back_image_path });

    if (photos.length) {
      mainPhoto.src = photos[0].src;
      mainPhoto.alt = `${bottle.name} (${photos[0].label})`;
      switcher.innerHTML = photos.map((p, idx) =>
        `<button type="button" class="btn ${idx === 0 ? "btn-outline" : "btn-ghost"}" data-idx="${idx}">${escapeHtml(p.label)}</button>`
      ).join("");
      switcher.querySelectorAll("button").forEach((btn) => {
        btn.addEventListener("click", () => {
          const idx = Number(btn.dataset.idx);
          mainPhoto.src = photos[idx].src;
          mainPhoto.alt = `${bottle.name} (${photos[idx].label})`;
          switcher.querySelectorAll("button").forEach((b2, i2) => {
            b2.classList.toggle("btn-outline", i2 === idx);
            b2.classList.toggle("btn-ghost", i2 !== idx);
          });
        });
      });
    } else {
      mainPhoto.src = "";
      mainPhoto.alt = "写真なし";
      switcher.innerHTML = "";
    }

    const smv = formatSmv(bottle.smv);
    const specs = [
      ["原料米", bottle.rice],
      ["精米歩合", bottle.polishing_ratio ? `${bottle.polishing_ratio}%` : null],
      ["アルコール度数", bottle.abv ? `${bottle.abv}%` : null],
      ["日本酒度", smv],
      ["酸度 / アミノ酸度", [bottle.acidity, bottle.amino_acidity].some((x) => x !== null && x !== undefined) ? `${bottle.acidity ?? "—"} / ${bottle.amino_acidity ?? "—"}` : null],
      ["使用酵母", bottle.yeast],
      ["容量", bottle.volume_ml ? `${bottle.volume_ml}ml` : null],
      ["製造・出荷年月", bottle.bottled_ym],
      ["保管場所", bottle.location],
      ["本数 / 残量", `${bottle.quantity}本 / ${bottle.remaining_pct}%`],
      ["おすすめの飲み方", bottle.serving_temp],
      ["入庫日", bottle.acquired_on],
      ["開栓日 / 飲み切り日", [bottle.opened_on, bottle.finished_on].filter(Boolean).join(" → ") || null],
    ].filter(([, v]) => v !== null && v !== undefined && v !== "");

    $("detail-specs").innerHTML = specs.map(([k, v]) => `
      <div class="spec-item">
        <dt>${escapeHtml(k)}</dt>
        <dd>${escapeHtml(v)}</dd>
      </div>
    `).join("");

    const labelWrap = $("detail-label-notes-wrap");
    if (bottle.label_notes) {
      $("detail-label-notes").textContent = bottle.label_notes;
      labelWrap.classList.remove("hidden");
    } else {
      labelWrap.classList.add("hidden");
    }

    const tasteWrap = $("detail-tasting-notes-wrap");
    if (bottle.tasting_notes) {
      $("detail-tasting-notes").textContent = bottle.tasting_notes;
      tasteWrap.classList.remove("hidden");
    } else {
      tasteWrap.classList.add("hidden");
    }

    const confWrap = $("detail-confidential-wrap");
    if (state.role === "admin" && (bottle.private_notes || bottle.purchase_price_jpy)) {
      $("detail-price").textContent = bottle.purchase_price_jpy ? `購入価格: ¥${Number(bottle.purchase_price_jpy).toLocaleString()}` : "";
      $("detail-private-notes").textContent = bottle.private_notes || "";
      confWrap.classList.remove("hidden");
    } else {
      confWrap.classList.add("hidden");
    }

    const isAdmin = state.role === "admin";
    $("detail-admin-actions").classList.toggle("hidden", !isAdmin);
    if (isAdmin) {
      $("btn-action-open").classList.toggle("hidden", bottle.status !== "sealed");
      $("btn-action-finish").classList.toggle("hidden", bottle.status === "empty");
    }

    await loadTastingLogs(bottle.id);
    if (!dlg.open) dlg.showModal();
  }

  async function loadTastingLogs(bottleId) {
    const list = $("detail-logs");
    list.innerHTML = `<li class="muted">読み込み中…</li>`;
    try {
      const logs = await sqlqlQuery(
        `SELECT id, event_type, temperature, rating, comment, logged_on FROM tasting_logs WHERE bottle_id = ${Number(bottleId)} ORDER BY logged_on DESC, id DESC`,
        "load tasting logs"
      );
      if (!logs.length) {
        list.innerHTML = `<li class="muted">まだ記録がありません。</li>`;
        return;
      }
      list.innerHTML = logs.map((l) => {
        const stars = l.rating ? "★".repeat(l.rating) + "☆".repeat(5 - l.rating) : "";
        const meta = [
          l.logged_on,
          EVENT_LABELS[l.event_type] || l.event_type,
          l.temperature,
          stars,
        ].filter(Boolean).join(" · ");
        return `
          <li class="log-item">
            <div class="log-meta">${escapeHtml(meta)}</div>
            <div>${escapeHtml(l.comment)}</div>
          </li>
        `;
      }).join("");
    } catch (err) {
      list.innerHTML = `<li class="form-error">${escapeHtml(err.message)}</li>`;
    }
  }

  // Live Query via SQLQL `EMIT CHANGES` SSE stream
  function startLiveSubscription() {
    if (state.sseAbort) state.sseAbort.abort();
    const controller = new AbortController();
    state.sseAbort = controller;

    const badge = $("live-badge");
    const badgeText = $("live-badge-text");

    (async () => {
      try {
        const res = await fetch("/sqlql", {
          method: "POST",
          headers: { ...authHeaders(), Accept: "text/event-stream" },
          body: JSON.stringify({
            sql: "SELECT id, status, remaining_pct, updated_at FROM sake_bottles ORDER BY id EMIT CHANGES",
            why: "live cellar inventory sync",
          }),
          signal: controller.signal,
        });

        if (!res.ok || !res.body) throw new Error(`HTTP ${res.status}`);
        badge.classList.add("connected");
        badgeText.textContent = "LIVE · SSE";

        const reader = res.body.getReader();
        const decoder = new TextDecoder();
        let buffer = "";
        let sawSnapshot = false;

        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          buffer += decoder.decode(value, { stream: true });
          const frames = buffer.split("\n\n");
          buffer = frames.pop() || "";

          for (const frame of frames) {
            if (frame.includes("event: snapshot")) {
              sawSnapshot = true;
            } else if (frame.includes("event: update") && sawSnapshot) {
              await reloadAll();
              showToast("地下セラーの在庫がリアルタイム更新されました");
            }
          }
        }
      } catch (err) {
        if (err.name === "AbortError") return;
        badge.classList.remove("connected");
        badgeText.textContent = "OFFLINE";
        setTimeout(() => startLiveSubscription(), 6000);
      }
    })();
  }

  async function reloadAll() {
    await Promise.all([loadSummary(), loadFilterOptions(), loadBottles()]);
    if ($("detail-dialog").open && state.currentBottle) {
      const updated = state.bottles.find((b) => Number(b.id) === Number(state.currentBottle.id));
      if (updated) {
        await openDetailModal(updated);
      } else {
        $("detail-dialog").close();
      }
    }
  }

  // Bottle Add / Edit Form
  function openBottleForm(bottle = null) {
    $("bf-error").classList.add("hidden");
    $("bottle-form-title").textContent = bottle ? `編集: ${bottle.name}` : "日本酒を追加";
    $("bf-id").value = bottle ? bottle.id : "";
    $("bf-name").value = bottle?.name || "";
    $("bf-kana").value = bottle?.kana || "";
    $("bf-brewery").value = bottle?.brewery || "";
    $("bf-category").value = bottle?.category || "純米酒";
    $("bf-prefecture").value = bottle?.prefecture || "島根県";
    $("bf-municipality").value = bottle?.municipality || "";
    $("bf-brew-year").value = bottle?.brew_year || "";
    $("bf-rice").value = bottle?.rice || "";
    $("bf-polishing").value = bottle?.polishing_ratio ?? "";
    $("bf-abv").value = bottle?.abv ?? "";
    $("bf-smv").value = bottle?.smv ?? "";
    $("bf-acidity").value = bottle?.acidity ?? "";
    $("bf-yeast").value = bottle?.yeast || "";
    $("bf-volume").value = bottle?.volume_ml ?? 1800;
    $("bf-bottled-ym").value = bottle?.bottled_ym || "";
    $("bf-location").value = bottle?.location || "地下セラー";
    $("bf-status").value = bottle?.status || "sealed";
    $("bf-remaining").value = bottle?.remaining_pct ?? 100;
    $("bf-serving").value = bottle?.serving_temp || "";
    $("bf-label-notes").value = bottle?.label_notes || "";
    $("bf-price").value = bottle?.purchase_price_jpy ?? "";
    $("bf-private-notes").value = bottle?.private_notes || "";
    $("bottle-form-dialog").showModal();
  }

  function optionalInt(val) {
    return val === "" || val === null ? null : parseInt(val, 10);
  }

  function optionalNum(val) {
    return val === "" || val === null ? null : Number(val);
  }

  function optionalStr(val) {
    const s = String(val || "").trim();
    return s ? s : null;
  }

  // Quick Admin Action Dialogs
  function openQuickAction(kind, bottle) {
    const dlg = $("action-dialog");
    const fields = $("action-fields");
    const errEl = $("action-error");
    errEl.classList.add("hidden");
    const submitBtn = $("action-submit");
    submitBtn.className = "btn btn-primary";

    if (kind === "open") {
      $("action-title").textContent = `開栓記録: ${bottle.name}`;
      submitBtn.textContent = "開栓を記録";
      fields.innerHTML = `
        <label class="field"><span>開栓後の残量 (%)</span><input id="qa-rem" type="number" min="1" max="100" class="input" value="90" /></label>
        <label class="field"><span>飲用温度</span><input id="qa-temp" type="text" class="input" placeholder="例: ぬる燗 45℃ / 常温" /></label>
        <label class="field"><span>初回テイスティングメモ</span><textarea id="qa-comment" class="input" rows="3" placeholder="開けたての香りや味わい"></textarea></label>
      `;
    } else if (kind === "taste") {
      $("action-title").textContent = `テイスティング記録: ${bottle.name}`;
      submitBtn.textContent = "記録を追加";
      fields.innerHTML = `
        <label class="field"><span>飲用温度</span><input id="qa-temp" type="text" class="input" placeholder="例: 上燗 55℃ / 冷酒" /></label>
        <label class="field"><span>評価 (1〜5)</span><input id="qa-rating" type="number" min="1" max="5" class="input" value="4" /></label>
        <label class="field"><span>残量更新 (%)</span><input id="qa-rem" type="number" min="0" max="100" class="input" value="${Number(bottle.remaining_pct ?? 50)}" /></label>
        <label class="field"><span>感想 *</span><textarea id="qa-comment" class="input" rows="3" required placeholder="味わいの変化・料理との相性など"></textarea></label>
      `;
    } else if (kind === "finish") {
      $("action-title").textContent = `飲み切り記録: ${bottle.name}`;
      submitBtn.textContent = "飲み切りにする";
      fields.innerHTML = `
        <label class="field"><span>総合評価 (1〜5)</span><input id="qa-rating" type="number" min="1" max="5" class="input" value="5" /></label>
        <label class="field"><span>飲み切り時の感想</span><textarea id="qa-comment" class="input" rows="3" placeholder="リピートしたい度・一番美味しかった温度など"></textarea></label>
      `;
    }

    const form = $("action-form");
    form.onsubmit = async (e) => {
      e.preventDefault();
      errEl.classList.add("hidden");
      try {
        if (kind === "open") {
          await sqlqlCommand("open_sake_bottle", {
            bottle_id: Number(bottle.id),
            remaining_pct: optionalInt($("qa-rem").value),
            temperature: optionalStr($("qa-temp").value),
            comment: optionalStr($("qa-comment").value),
          });
          showToast("開栓を記録しました");
        } else if (kind === "taste") {
          await sqlqlCommand("log_tasting", {
            bottle_id: Number(bottle.id),
            temperature: optionalStr($("qa-temp").value),
            rating: optionalInt($("qa-rating").value),
            remaining_pct: optionalInt($("qa-rem").value),
            comment: $("qa-comment").value.trim(),
          });
          showToast("テイスティング記録を追加しました");
        } else if (kind === "finish") {
          await sqlqlCommand("finish_sake_bottle", {
            bottle_id: Number(bottle.id),
            rating: optionalInt($("qa-rating").value),
            comment: optionalStr($("qa-comment").value),
          });
          showToast("飲み切りとして記録しました");
        }
        dlg.close();
        await reloadAll();
      } catch (err) {
        errEl.textContent = err.message;
        errEl.classList.remove("hidden");
      }
    };

    dlg.showModal();
  }

  // Two-step SQLQL confirmation delete flow
  async function handleDeleteBottle(bottle) {
    const dlg = $("action-dialog");
    const fields = $("action-fields");
    const errEl = $("action-error");
    errEl.classList.add("hidden");

    try {
      const challenge = await sqlqlCommand("delete_sake_bottle", { bottle_id: Number(bottle.id) });
      if (!challenge.confirmation_required) {
        showToast("削除しました");
        $("detail-dialog").close();
        await reloadAll();
        return;
      }

      $("action-title").textContent = "削除の確認（SQLQL 2段階確認）";
      $("action-submit").textContent = "完全に削除する";
      $("action-submit").className = "btn btn-danger";
      fields.innerHTML = `
        <p class="muted"><strong>${escapeHtml(bottle.name)}</strong> を台帳から削除します。この操作は取り消せません。</p>
        <p class="muted" style="font-family:var(--font-mono);font-size:0.75rem;">confirmation_token: ${escapeHtml(challenge.confirmation_token)}</p>
      `;

      $("action-form").onsubmit = async (e) => {
        e.preventDefault();
        try {
          await sqlqlCommand("delete_sake_bottle", { bottle_id: Number(bottle.id) }, challenge.confirmation_token);
          dlg.close();
          $("detail-dialog").close();
          showToast("ボトルを削除しました");
          await reloadAll();
        } catch (err) {
          errEl.textContent = err.message;
          errEl.classList.remove("hidden");
        }
      };
      dlg.showModal();
    } catch (err) {
      showToast(`削除エラー: ${err.message}`);
    }
  }

  function wireEvents() {
    document.querySelectorAll("[data-close-dialog]").forEach((btn) => {
      btn.addEventListener("click", () => $(btn.dataset.closeDialog).close());
    });

    // Status tabs
    document.querySelectorAll(".tab").forEach((tab) => {
      tab.addEventListener("click", () => {
        document.querySelectorAll(".tab").forEach((t) => t.classList.remove("active"));
        tab.classList.add("active");
        state.filters.status = tab.dataset.status;
        loadBottles();
      });
    });

    // Search & filter inputs
    let searchTimer;
    $("search-input").addEventListener("input", (e) => {
      state.filters.search = e.target.value;
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => loadBottles(), 180);
    });
    $("filter-brewery").addEventListener("change", (e) => {
      state.filters.brewery = e.target.value;
      loadBottles();
    });
    $("filter-category").addEventListener("change", (e) => {
      state.filters.category = e.target.value;
      loadBottles();
    });
    $("sort-select").addEventListener("change", (e) => {
      state.filters.sort = e.target.value;
      loadBottles();
    });

    // SQLQL Console
    $("btn-sql-console").addEventListener("click", () => {
      $("sql-console-panel").classList.toggle("hidden");
    });
    $("btn-close-console").addEventListener("click", () => {
      $("sql-console-panel").classList.add("hidden");
    });
    document.querySelectorAll(".preset-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        $("sql-input").value = btn.dataset.sql;
        runSqlConsole();
      });
    });
    $("btn-run-sql").addEventListener("click", runSqlConsole);

    // Auth
    $("btn-auth").addEventListener("click", async () => {
      if (state.role === "admin") {
        state.token = "";
        sessionStorage.removeItem(TOKEN_KEY);
        state.consoleAbort?.abort();
        state.sseAbort?.abort();
        state.bottles = [];
        state.currentBottle = null;
        state.role = "anonymous";
        state.actor = "anonymous";
        updateAuthUI();
        for (const id of ["sql-output", "sql-status", "detail-price", "detail-private-notes", "toast"]) {
          $(id).textContent = "";
        }
        for (const id of ["sql-input", "auth-token-input", "bf-price", "bf-private-notes"]) {
          $(id).value = "";
        }
        await refreshAuthStatus();
        startLiveSubscription();
        await reloadAll();
        showToast("ログアウトしました");
      } else {
        $("auth-error").classList.add("hidden");
        $("auth-token-input").value = "";
        $("auth-dialog").showModal();
      }
    });

    $("auth-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const candidate = $("auth-token-input").value.trim();
      $("auth-error").classList.add("hidden");
      try {
        const res = await fetch("/auth/status", {
          headers: { Authorization: `Bearer ${candidate}` },
        });
        if (!res.ok) throw new Error("トークンが正しくありません");
        const data = await res.json();
        if (data.role !== "admin") throw new Error("管理者権限が付与されませんでした");

        state.token = candidate;
        sessionStorage.setItem(TOKEN_KEY, candidate);
        await refreshAuthStatus();
        $("auth-dialog").close();
        await reloadAll();
        showToast(`管理者 (${state.actor}) としてログインしました`);
      } catch (err) {
        $("auth-error").textContent = err.message;
        $("auth-error").classList.remove("hidden");
      }
    });

    // Add & Edit bottle
    $("btn-add-bottle").addEventListener("click", () => openBottleForm(null));
    $("bottle-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const errEl = $("bf-error");
      errEl.classList.add("hidden");
      const idVal = $("bf-id").value;

      const args = {
        name: $("bf-name").value.trim(),
        kana: optionalStr($("bf-kana").value),
        brewery: $("bf-brewery").value.trim(),
        category: optionalStr($("bf-category").value),
        prefecture: optionalStr($("bf-prefecture").value),
        municipality: optionalStr($("bf-municipality").value),
        brew_year: optionalStr($("bf-brew-year").value),
        rice: optionalStr($("bf-rice").value),
        polishing_ratio: optionalInt($("bf-polishing").value),
        abv: optionalNum($("bf-abv").value),
        smv: optionalNum($("bf-smv").value),
        acidity: optionalNum($("bf-acidity").value),
        yeast: optionalStr($("bf-yeast").value),
        volume_ml: optionalInt($("bf-volume").value),
        bottled_ym: optionalStr($("bf-bottled-ym").value),
        location: optionalStr($("bf-location").value),
        status: $("bf-status").value,
        remaining_pct: optionalInt($("bf-remaining").value),
        serving_temp: optionalStr($("bf-serving").value),
        label_notes: optionalStr($("bf-label-notes").value),
        purchase_price_jpy: optionalInt($("bf-price").value),
        private_notes: optionalStr($("bf-private-notes").value),
      };

      try {
        if (idVal) {
          await sqlqlCommand("update_sake_bottle", { bottle_id: Number(idVal), ...args });
          showToast("ボトル情報を更新しました");
        } else {
          await sqlqlCommand("add_sake_bottle", args);
          showToast("新しい日本酒を登録しました");
        }
        $("bottle-form-dialog").close();
        await reloadAll();
      } catch (err) {
        errEl.textContent = err.message;
        errEl.classList.remove("hidden");
      }
    });

    // Detail admin action buttons
    $("btn-action-open").addEventListener("click", () => openQuickAction("open", state.currentBottle));
    $("btn-action-taste").addEventListener("click", () => openQuickAction("taste", state.currentBottle));
    $("btn-action-finish").addEventListener("click", () => openQuickAction("finish", state.currentBottle));
    $("btn-action-edit").addEventListener("click", () => openBottleForm(state.currentBottle));
    $("btn-action-delete").addEventListener("click", () => handleDeleteBottle(state.currentBottle));
  }

  async function runSqlConsole() {
    const sql = $("sql-input").value.trim();
    const out = $("sql-output");
    const status = $("sql-status");
    out.classList.remove("hidden", "error");
    status.textContent = "実行中…";
    state.consoleAbort?.abort();
    state.consoleAbort = new AbortController();
    const { signal } = state.consoleAbort;
    const t0 = performance.now();
    try {
      const rows = await sqlqlQuery(sql, "interactive sqlql console", signal);
      if (signal.aborted) return;
      const ms = (performance.now() - t0).toFixed(1);
      status.textContent = `200 OK · ${rows.length} rows · ${ms}ms`;
      out.textContent = JSON.stringify(rows, null, 2);
    } catch (err) {
      if (signal.aborted) return;
      status.textContent = `Error: ${err.message}`;
      out.classList.add("error");
      out.textContent = JSON.stringify({ error: err.message }, null, 2);
    }
  }

  async function boot() {
    window.addEventListener("beforeunload", () => {
      if (state.sseAbort) state.sseAbort.abort();
    });
    wireEvents();
    await refreshAuthStatus();
    await reloadAll();
    startLiveSubscription();
  }

  boot();
})();
