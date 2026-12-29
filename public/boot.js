(() => {
  const script = document.createElement("script");
  if (new URLSearchParams(location.search).has("legacy")) {
    const link = document.getElementById("switch-ui");
    document.getElementById("bottle-grid").classList.add("bottle-grid");
    link.href = "/";
    link.textContent = "Funicular版";
    for (const el of document.querySelectorAll(".console-header code:first-child, #btn-run-sql")) {
      el.textContent = el.textContent.replace("QUERY /sqlql", "POST /sqlql");
    }
    document.getElementById("loading").remove();
    script.src = "/app.js";
  } else {
    // PicoRuby dispatches DOM handlers asynchronously, after the native default action.
    document.addEventListener("submit", event => event.preventDefault());
    let toastTimer;
    window.showToast = message => {
      const toast = document.getElementById("toast");
      toast.textContent = message;
      toast.classList.remove("hidden");
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => toast.classList.add("hidden"), 3000);
    };
    window.prettyRows = json => JSON.stringify(JSON.parse(json), null, 2);
    // The brewery year in progress: it starts on July 1. PicoRuby calls it with a dummy argument.
    window.brewYearNow = () => {
      const today = new Date();
      return today.getFullYear() - (today.getMonth() < 6 ? 1 : 0);
    };
    // Show a popover just below `anchor`, or above it when there is no room below.
    window.placeNear = (box, anchor) => {
      const at = anchor.getBoundingClientRect();
      box.hidePopover();
      box.showPopover();
      const gap = 6, edge = 8;
      const left = Math.max(edge, Math.min(at.left, innerWidth - box.offsetWidth - edge));
      const below = at.bottom + gap;
      const fits = below + box.offsetHeight + edge <= innerHeight || at.top - gap - box.offsetHeight < edge;
      box.style.left = left + "px";
      box.style.top = (fits ? below : at.top - gap - box.offsetHeight) + "px";
      // The popover is fixed to the viewport, so it would drift away from a scrolled term.
      for (const pane of [box.parentElement.querySelector(".modal-body"), window]) {
        pane.addEventListener("scroll", () => box.hidePopover(), { once: true });
      }
    };
    document.getElementById("bottle-grid").addEventListener("keydown", event => {
      if (event.key === " ") event.preventDefault();
    });
    let timer;
    document.getElementById("search-input").addEventListener("input", () => {
      clearTimeout(timer);
      timer = setTimeout(() => document.dispatchEvent(new Event("search-ready")), 180);
    });
    script.src = "/vendor/funicular/init.iife.js";
  }
  document.body.appendChild(script);
})();

// EventSource cannot send a body. Keep stream decoding and cancellation in Fetch.
let stream;
window.sqlqlStream = (path, method, token, body) => {
  stream?.abort();
  stream = new AbortController();
  const { signal } = stream;
  const headers = { "Content-Type": "application/json", Accept: "text/event-stream" };
  if (token) headers.Authorization = "Bearer " + token;
  const notify = type => {
    if (!signal.aborted) document.dispatchEvent(new Event(type));
  };
  async function connect() {
    try {
      let res = await fetch(path, { method, headers, body, signal });
      if (method === "QUERY" && [405, 501].includes(res.status)) {
        method = "POST";
        res = await fetch(path, { method, headers, body, signal });
      }
      if (!res.ok || !res.headers.get("Content-Type")?.startsWith("text/event-stream")) {
        throw new Error("Live Query unavailable");
      }
      const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
      let buffer = "";
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        const frames = (buffer + value).split(/\r?\n\r?\n/);
        buffer = frames.pop();
        for (const frame of frames) {
          if (/^event: *(snapshot|update)\s*$/m.test(frame)) notify("sqlql-change");
        }
      }
    } catch (error) {
      if (signal.aborted) return;
      console.warn("Live Query disconnected", error);
    }
    if (signal.aborted) return;
    notify("sqlql-offline");
    setTimeout(() => { if (!signal.aborted) connect(); }, 6000);
  }
  connect();
};
window.addEventListener("pagehide", () => stream?.abort());
window.addEventListener("pageshow", e => { if (e.persisted) location.reload(); });
