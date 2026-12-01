/*
 * po1fw - 咕咕云腾讯大带宽（po1）防火墙自动加白 · Egern 原生脚本
 *
 * 接口：
 *   GET https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=<ctecsfw_...>[&slot=N]
 */

const API_URL = "https://www.guguyun.com/cany_tencentecs/firewall/whitelist";
const STORE_PREFIX = "po1_fw_";
const HTTP_RETRY = 3;
const HTTP_RETRY_DELAY_MS = 1500;

function parseTokens(raw) {
  let str = String(raw || "").trim();
  if (/^["'].*["']$/.test(str)) str = str.slice(1, -1).trim();
  return str
    .split(/[,，|;、\s]+/)
    .map((s) => s.trim())
    .filter((s) => s.indexOf("ctecsfw_") === 0)
    .map((s) => {
      const at = s.indexOf("@");
      if (at === -1) return { token: s, slot: null, invalidError: null };
      const tok = s.slice(0, at);
      const slotRaw = s.slice(at + 1);
      if (!/^\d+$/.test(slotRaw)) {
        return {
          token: tok,
          slot: null,
          invalidError: "槽位号 '@" + slotRaw + "' 无效（须为数字，如 @0）",
        };
      }
      return { token: tok, slot: parseInt(slotRaw, 10), invalidError: null };
    })
    .filter((item) => {
      if (/[^\x20-\x7E]/.test(item.token)) return false;
      if (!/^ctecsfw_[A-Za-z0-9_-]+$/.test(item.token) && !item.invalidError) {
        item.invalidError = "token 含非法字符";
      }
      return true;
    });
}

function onCellular(ctx) {
  try {
    const d = ctx.device || {};
    const onWifi = !!(d.wifi && d.wifi.ssid);
    const hasCell = !!(d.cellular && (d.cellular.carrier || d.cellular.radio));
    return !onWifi && hasCell;
  } catch (e) {
    return false;
  }
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function isRetryable(status, text) {
  if (!status) return true;
  if (status >= 500 || status === 429) return true;
  if (status === 200) {
    try {
      JSON.parse(text);
      return false;
    } catch (e) {
      return true;
    }
  }
  return false;
}

async function httpGetOnce(ctx, url) {
  let status = 0;
  let text = "";
  try {
    const resp = await ctx.http.get(url, {
      headers: { Accept: "application/json" },
      timeout: 15000,
    });
    status = resp.status || 200;
    text = typeof resp.text === "function" ? await resp.text() : String(resp.body || "");
    return { status, body: text, error: null };
  } catch (err) {
    const msg = String((err && err.message) || err || "网络错误");
    const m = msg.match(/status:\s*(\d+)/i);
    if (m) status = parseInt(m[1], 10);
    return { status, body: "", error: msg };
  }
}

async function apiCall(ctx, item) {
  if (item.invalidError) return { ok: false, error: item.invalidError };

  let url = API_URL + "?token=" + encodeURIComponent(item.token);
  if (item.slot !== null && item.slot !== undefined) {
    url += "&slot=" + encodeURIComponent(String(item.slot));
  }

  for (let n = 1; n <= HTTP_RETRY; n++) {
    const res = await httpGetOnce(ctx, url);
    if ((res.error || isRetryable(res.status, res.body)) && n < HTTP_RETRY) {
      await sleep(HTTP_RETRY_DELAY_MS);
      continue;
    }
    if (res.error) return { ok: false, error: res.error };
    if (res.status !== 200) return { ok: false, error: "HTTP " + res.status };

    let json;
    try {
      json = JSON.parse(res.body);
    } catch (e) {
      return { ok: false, error: "响应非有效 JSON" };
    }

    if (Number(json.status) !== 200) {
      return { ok: false, error: json.msg || "接口异常 status=" + json.status };
    }

    const d = json.data || {};
    return {
      ok: true,
      cidr: d.cidr || "",
      action: d.action || "ok",
      mode: d.mode || "fifo",
      changed: Number(d.changed || 0),
      slot: d.slot !== null && d.slot !== undefined ? d.slot : d.matched_slot,
      removed: d.removed_cidr || "",
      msg: json.msg || "加白成功",
    };
  }
  return { ok: false, error: "重试耗尽" };
}

export default async function (ctx) {
  try {
    const tokens = parseTokens(ctx.env && ctx.env.tokens);
    if (tokens.length === 0) {
      ctx.notify({
        title: "咕咕云 po1 防火墙加白",
        subtitle: "未配置 token",
        body: "请在模块参数 tokens 中填入 ctecsfw_ token，多个用英文逗号分割",
      });
      return;
    }

    const cellular = onCellular(ctx);
    const results = await Promise.all(
      tokens.map(async (item, i) => ({ item, st: await apiCall(ctx, item), i }))
    );

    let okCount = 0;
    let exitIp = "?";
    let shouldNotify = false;
    const lines = [];

    for (let i = 0; i < results.length; i++) {
      const { item, st } = results[i];
      const kvKey = STORE_PREFIX + i;
      const pin =
        item.slot !== null && item.slot !== undefined
          ? " 📌" + item.slot
          : st.slot !== null && st.slot !== undefined
          ? " 📌" + st.slot
          : "";

      if (st.ok) {
        okCount++;
        if (st.cidr) exitIp = st.cidr;
        const extra = st.removed ? " (顶替 " + st.removed + ")" : "";
        lines.push("#" + (i + 1) + pin + " ✅ " + (st.cidr || "unknown") + " · " + st.action + extra);

        const slotKey = item.slot !== null && item.slot !== undefined ? String(item.slot) : "-";
        const state = (st.cidr || "?") + "|1|" + slotKey;
        try {
          if (st.changed === 1 || ctx.storage.get(kvKey) !== state) {
            ctx.storage.set(kvKey, state);
            shouldNotify = true;
          }
        } catch (e) {
          shouldNotify = true;
        }
      } else {
        lines.push("#" + (i + 1) + pin + " ❌ " + (st.error || "未知错误"));
        try {
          ctx.storage.set(kvKey, "ERR|0|-");
        } catch (e) {}
        shouldNotify = true;
      }
    }

    const allOk = okCount === results.length;
    const title =
      "po1 加白 " + okCount + "/" + results.length + " · 出口 " + exitIp + (cellular ? " 📶" : "");
    if (shouldNotify || !allOk) {
      ctx.notify({ title: "咕咕云 po1 防火墙加白", subtitle: title, body: lines.join("\n") });
    }
  } catch (e) {
    const msg = String((e && e.message) || e);
    ctx.notify({ title: "咕咕云 po1 防火墙加白", subtitle: "脚本异常", body: msg });
  }
}
