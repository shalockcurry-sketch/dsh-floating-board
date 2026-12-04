// @local/dsh-floating-board — client (browser) half.
//
// Adds a "桌面看板" tab to the right sidebar. The tab is only a control
// surface: the actual board is a WPF always-on-top window launched by the host
// half, so it stays visible outside DSH.

window.__ModuleLoader__.load({
  id: "@local/dsh-floating-board",
  factory(require) {
    const React = require("react");
    const h = React.createElement;
    const KIND = "dsh-floating-board";
    const STATUS_URL = "api/dsh-floating-board/status";
    const OPEN_URL = "api/dsh-floating-board/open";
    const REFRESH_URL = "api/dsh-floating-board/refresh";

    function BoardIcon() {
      return h(
        "svg",
        {
          xmlns: "http://www.w3.org/2000/svg",
          width: 16,
          height: 16,
          viewBox: "0 0 24 24",
          fill: "none",
          stroke: "currentColor",
          strokeWidth: 1.7,
          strokeLinecap: "round",
          strokeLinejoin: "round",
          "aria-hidden": true,
        },
        h("rect", { x: 3, y: 4, width: 18, height: 16, rx: 3 }),
        h("path", { d: "M3 9h18" }),
        h("path", { d: "M7 13v3M12 12v4M17 14v2" }),
      );
    }

    function ensureStyle() {
      if (document.getElementById("dsh-floating-board-style")) return;
      const style = document.createElement("style");
      style.id = "dsh-floating-board-style";
      style.textContent = `
        .dfb-panel { display: flex; flex-direction: column; gap: 10px; padding: 14px 12px; color: inherit; font-size: 12px; }
        .dfb-head { display: flex; align-items: flex-start; gap: 9px; }
        .dfb-logo { width: 30px; height: 30px; border-radius: 9px; flex: 0 0 auto; display: grid; place-items: center;
          background: color-mix(in srgb, currentColor 8%, transparent); border: 1px solid color-mix(in srgb, currentColor 14%, transparent); }
        .dfb-title { font-size: 13px; font-weight: 650; line-height: 1.25; }
        .dfb-desc { margin-top: 2px; font-size: 10.5px; line-height: 1.5; opacity: .58; }
        .dfb-status { display: flex; align-items: center; gap: 6px; font-size: 10.5px; opacity: .72; }
        .dfb-dot { width: 6px; height: 6px; border-radius: 50%; background: #62d7a3; box-shadow: 0 0 0 3px rgba(98,215,163,.12); }
        .dfb-dot.off { background: #f0a36a; box-shadow: 0 0 0 3px rgba(240,163,106,.12); }
        .dfb-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 7px; }
        .dfb-conv { display: flex; align-items: center; gap: 7px; padding: 7px 9px; border-radius: 9px;
          border: 1px solid color-mix(in srgb, currentColor 10%, transparent); font-size: 10.5px; opacity: .78; }
        .dfb-conv span:last-child { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .dfb-stat { border: 1px solid color-mix(in srgb, currentColor 11%, transparent); border-radius: 10px;
          padding: 8px 9px; background: color-mix(in srgb, currentColor 4%, transparent); }
        .dfb-stat span { display: block; font-size: 9.5px; opacity: .55; }
        .dfb-stat b { display: block; margin-top: 2px; font-size: 16px; font-weight: 650; line-height: 1.2; }
        .dfb-actions { display: flex; gap: 7px; margin-top: 1px; }
        .dfb-btn { flex: 1; height: 30px; border: 0; border-radius: 8px; cursor: pointer; font-size: 11px; font-weight: 600;
          background: #5cc8ff; color: #06131f; }
        .dfb-btn:disabled { opacity: .55; cursor: default; }
        .dfb-btn.secondary { background: transparent; color: inherit; border: 1px solid color-mix(in srgb, currentColor 16%, transparent); }
        .dfb-note { min-height: 13px; font-size: 10px; opacity: .58; }
        .dfb-note.ok { color: #62d7a3; opacity: .9; }
        .dfb-note.err { color: #f0a36a; opacity: .95; }
        .dfb-workbench { display: flex; align-items: center; justify-content: space-between; gap: 8px;
          padding-top: 8px; border-top: 1px solid color-mix(in srgb, currentColor 9%, transparent); font-size: 10.5px; opacity: .68; }
      `;
      document.head.appendChild(style);
    }

    function readUrl(path) {
      return new URL(path, document.baseURI).href;
    }

    function Panel() {
      const [data, setData] = React.useState(null);
      const [error, setError] = React.useState("");
      const [note, setNote] = React.useState("");
      const [noteClass, setNoteClass] = React.useState("");
      const [busy, setBusy] = React.useState(false);

      const load = React.useCallback(async () => {
        try {
          const res = await fetch(readUrl(STATUS_URL), { credentials: "include", cache: "no-store" });
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          const next = await res.json();
          setData(next);
          setError("");
        } catch (err) {
          setError(err && err.message ? err.message : String(err));
        }
      }, []);

      React.useEffect(() => {
        load();
        const timer = window.setInterval(load, 10000);
        return () => window.clearInterval(timer);
      }, [load]);

      const open = async () => {
        setBusy(true);
        setNote("");
        try {
          const res = await fetch(readUrl(OPEN_URL), { method: "POST", credentials: "include" });
          const body = await res.json().catch(() => ({}));
          if (!res.ok || body.ok === false) throw new Error(body.error || `HTTP ${res.status}`);
          setNote("已发送打开请求");
          setNoteClass("ok");
        } catch (err) {
          setNote(`打开失败：${err && err.message ? err.message : String(err)}`);
          setNoteClass("err");
        } finally {
          setBusy(false);
        }
      };

      const refresh = async () => {
        setBusy(true);
        setNote("");
        try {
          const res = await fetch(readUrl(REFRESH_URL), { method: "POST", credentials: "include" });
          const body = await res.json().catch(() => ({}));
          if (!res.ok || body.ok === false) throw new Error(body.error || `HTTP ${res.status}`);
          if (body.data) setData(body.data);
          setNote("数据已刷新");
          setNoteClass("ok");
        } catch (err) {
          setNote(`刷新失败：${err && err.message ? err.message : String(err)}`);
          setNoteClass("err");
        } finally {
          setBusy(false);
        }
      };

      const overview = data && data.overview ? data.overview : {};
      const workbench = data && data.workbench ? data.workbench : {};
      const conversations = data && data.conversations ? data.conversations : {};
      const convItems = Array.isArray(conversations.items) ? conversations.items : [];
      const convActive = conversations.mode === "active" ? Number(conversations.active_count || 0) : 0;
      const convLatest = convItems[0] || null;
      const wbDays = workbench.data && workbench.data.exam ? workbench.data.exam.days : null;
      const updated = data && data.generated_at ? new Date(data.generated_at) : null;
      const updatedText = updated && !Number.isNaN(updated.getTime())
        ? updated.toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" })
        : "—";
      const offline = Boolean(error);

      return h(
        "div",
        { className: "dfb-panel" },
        h(
          "div",
          { className: "dfb-head" },
          h("div", { className: "dfb-logo" }, h(BoardIcon)),
          h(
            "div",
            null,
            h("div", { className: "dfb-title" }, "DSH 桌面看板"),
            h("div", { className: "dfb-desc" }, "总览 / 对话 / 工作台 / 任务 / 插件，常驻桌面，不挡 DSH。"),
          ),
        ),
        h(
          "div",
          { className: "dfb-status" },
          h("span", { className: `dfb-dot${offline ? " off" : ""}` }),
          h("span", null, offline ? "宿主未连接" : `DSH ${data && data.dsh ? data.dsh.profile : ""} · 数据 ${updatedText}`),
        ),
        h(
          "div",
          { className: "dfb-conv" },
          h("span", { className: `dfb-dot${convActive ? "" : " off"}` }),
          h(
            "span",
            null,
            convActive > 0
              ? `${convActive} 个对话活跃${convLatest && convLatest.title ? ` · ${convLatest.title}` : ""}`
              : "暂无活跃对话",
          ),
        ),
        h(
          "div",
          { className: "dfb-grid" },
          h("div", { className: "dfb-stat" }, h("span", null, "今日会话"), h("b", null, String(overview.sessions_today ?? "—"))),
          h("div", { className: "dfb-stat" }, h("span", null, "待办任务"), h("b", null, String(overview.tasks_open ?? "—"))),
          h("div", { className: "dfb-stat" }, h("span", null, "已装插件"), h("b", null, String(overview.plugins_total ?? "—"))),
          h("div", { className: "dfb-stat" }, h("span", null, "工作台"), h("b", null, wbDays != null ? `${wbDays} 天` : "未连接")),
        ),
        h(
          "div",
          { className: "dfb-actions" },
          h("button", { className: "dfb-btn", type: "button", onClick: open, disabled: busy }, "打开看板"),
          h("button", { className: "dfb-btn secondary", type: "button", onClick: refresh, disabled: busy }, "刷新数据"),
        ),
        h("div", { className: `dfb-note ${noteClass}` }, note || (offline ? `状态读取失败：${error}` : "")),
        h(
          "div",
          { className: "dfb-workbench" },
          h("span", null, "在 DSH 输入 /deskboard 也能打开"),
          h("span", null, workbench.available ? "工作台已连接" : "工作台未连接"),
        ),
      );
    }

    function apply(ctx) {
      ensureStyle();
      try {
        ctx.effect(
          () =>
            ctx.sidebarRightTabs.register({
              id: KIND,
              kind: KIND,
              priority: "extension",
              title: () => "桌面看板",
              guide: [
                {
                  id: "floating-board",
                  order: 24,
                  title: () => "桌面看板",
                  description: () => "总览 / 对话 / 工作台 / 任务 / 插件，独立悬浮窗",
                  icon: BoardIcon,
                },
              ],
            }),
          "dsh-floating-board: tab type",
        );
      } catch (error) {
        console.warn("[dsh-floating-board] 注册侧栏标签失败：", error);
      }
      try {
        ctx.effect(
          () =>
            ctx.slots.inject("sidebar.right.pane.tab", () =>
              ctx.slots.register(
                {
                  name: "sidebar.right.pane.tab",
                  key: KIND,
                  children: {},
                },
                Panel,
              ),
            ),
          "dsh-floating-board: tab body",
        );
      } catch (error) {
        console.warn("[dsh-floating-board] 注册侧栏正文失败：", error);
      }
    }

    return { inject: ["slots", "sidebarRightTabs"], apply };
  },
});
