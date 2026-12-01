/*
 * po1fw - 咕咕云腾讯大带宽（po1）防火墙自动加白
 * 兼容：Surge / Stash / Shadowrocket / Loon / Quantumult X
 * （Egern 使用独立原生模块 egern/po1-firewall-whitelist.js）
 *
 * 接口：
 *   GET https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=<ctecsfw_...>[&slot=N]
 *
 * 注意：
 * - 咕咕云接口仅支持 GET（POST 返回 404）
 * - 加白粒度为 /32 单 IP（entry_policy: "single_ip"），同 C 段换尾号也需重新加白
 * - 模块已内置 DOMAIN,www.guguyun.com,DIRECT 直连规则，确保上报本机真实公网 IP
 *
 * token 来源（优先级从高到低）：
 * 1. 模块参数 argument: tokens=ctecsfw_xxx,ctecsfw_yyy
 * 2. 持久化存储 key: "po1fw_tokens"（Quantumult X 可通过 BoxJs 或脚本写入）
 * 3. 下方 INLINE_TOKENS 常量
 */

var INLINE_TOKENS = "";

var API_URL = "https://www.guguyun.com/cany_tencentecs/firewall/whitelist";
var STORE_PREFIX = "po1_fw_";
var TOKENS_KEY = "po1fw_tokens";
var HTTP_RETRY = 3;
var HTTP_RETRY_DELAY_MS = 1500;

/* ---------- 环境兼容层 ---------- */

var isQX = typeof $task !== "undefined";

var envInfo = "";
try {
  if (typeof $environment !== "undefined" && $environment) {
    envInfo = JSON.stringify($environment).toLowerCase();
  }
} catch (e) {}

var isLoon = typeof $loon !== "undefined" || envInfo.indexOf("loon") >= 0;
var isSurgeFamily =
  envInfo.indexOf("surge-version") >= 0 ||
  envInfo.indexOf("shadowrocket") >= 0 ||
  envInfo.indexOf("stash") >= 0;

// timeout 单位差异：Surge/Shadowrocket/Stash 为秒；Loon/Quantumult X 为毫秒
var REQUEST_TIMEOUT = null;
if (isLoon || isQX) REQUEST_TIMEOUT = 15000;
else if (isSurgeFamily) REQUEST_TIMEOUT = 15;

function storeRead(key) {
  try {
    if (isQX) return $prefs.valueForKey(key);
    if (typeof $persistentStore !== "undefined") return $persistentStore.read(key);
  } catch (e) {}
  return null;
}

function storeWrite(value, key) {
  try {
    if (isQX) return $prefs.setValueForKey(String(value), key);
    if (typeof $persistentStore !== "undefined") return $persistentStore.write(String(value), key);
  } catch (e) {}
  return false;
}

function notify(title, subtitle, body) {
  try {
    if (isQX) $notify(title, subtitle, body);
    else if (typeof $notification !== "undefined") $notification.post(title, subtitle, body);
  } catch (e) {}
}

function safeDecodeURIComponent(s) {
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

function describeHttpError(error) {
  var text;
  if (error === null || error === undefined) text = "";
  else if (typeof error === "object")
    text = String(error.message || error.error || error.description || "");
  else text = String(error);
  text = text.replace(/^\s+|\s+$/g, "");
  return text || "网络请求失败或超时";
}

function onCellular() {
  try {
    if (typeof $network !== "undefined" && $network) {
      var v4 = $network.v4 || $network["v4"];
      if (v4 && v4.primaryInterface && String(v4.primaryInterface).indexOf("pdp_ip") === 0) {
        return true;
      }
      var wifi = $network.wifi;
      var cell = $network["cellular-data"];
      if ((!wifi || !wifi.ssid) && cell && (cell.carrier || cell.radio)) {
        return true;
      }
    }
  } catch (e) {}
  return false;
}

function getArgumentTokens() {
  if (typeof $argument === "undefined" || $argument === null || $argument === "") return "";
  if (typeof $argument === "object") {
    return String($argument.tokens || $argument["API tokens"] || "");
  }
  var s = String($argument).replace(/^\s+|\s+$/g, "");
  if (s.indexOf("{{{") >= 0 || s.indexOf("[{") >= 0) return "";
  var m = s.match(/(?:^|&)\s*tokens=([^&]*)/);
  if (m) return safeDecodeURIComponent(m[1]);
  return s.indexOf("ctecsfw_") >= 0 ? s : "";
}

function parseTokenEntries(raw) {
  var str = String(raw || "").replace(/^\s+|\s+$/g, "");
  if (/^["'].*["']$/.test(str)) str = str.slice(1, -1).replace(/^\s+|\s+$/g, "");
  if (!str) return [];

  var parts = str.split(/[,，|;、\s]+/);
  var entries = [];
  for (var i = 0; i < parts.length; i++) {
    var s = parts[i].replace(/^\s+|\s+$/g, "");
    if (!s || s.indexOf("ctecsfw_") !== 0) continue;
    var at = s.indexOf("@");
    var tok = at === -1 ? s : s.slice(0, at);
    var slot = null;
    var invalidError = null;
    if (at !== -1) {
      var slotRaw = s.slice(at + 1);
      if (!/^\d+$/.test(slotRaw)) {
        invalidError = "槽位号 '@" + slotRaw + "' 无效（须为数字，如 @0）";
      } else {
        slot = parseInt(slotRaw, 10);
      }
    }
    if (/[^\x20-\x7E]/.test(tok)) continue; // 忽略未替换的中文占位符
    if (!invalidError && !/^ctecsfw_[A-Za-z0-9_-]+$/.test(tok)) {
      invalidError = "token 含非法字符";
    }
    entries.push({ token: tok, slot: slot, invalidError: invalidError });
  }
  return entries;
}

function delay(ms) {
  return new Promise(function (resolve) {
    setTimeout(resolve, ms);
  });
}

function isRetryable(status, body) {
  if (!status) return true;
  if (status >= 500 || status === 429) return true;
  if (status === 200) {
    try {
      JSON.parse(body);
      return false;
    } catch (e) {
      return true;
    }
  }
  return false;
}

function httpGetOnce(url) {
  return new Promise(function (resolve) {
    var req = { url: url, headers: { Accept: "application/json" } };
    if (REQUEST_TIMEOUT !== null) req.timeout = REQUEST_TIMEOUT;

    if (isQX) {
      req.method = "GET";
      $task.fetch(req).then(
        function (resp) {
          resolve({ status: resp.statusCode || 0, body: resp.body || "", error: null });
        },
        function (err) {
          resolve({ status: 0, body: "", error: describeHttpError(err) });
        }
      );
    } else {
      $httpClient.get(req, function (err, resp, body) {
        if (err) {
          resolve({ status: 0, body: "", error: describeHttpError(err) });
        } else {
          resolve({
            status: resp ? resp.status || resp.statusCode || 0 : 0,
            body: body || "",
            error: null,
          });
        }
      });
    }
  });
}

function apiCall(token, slot) {
  var url = API_URL + "?token=" + encodeURIComponent(token);
  if (slot !== null && slot !== undefined && slot !== "") {
    url += "&slot=" + encodeURIComponent(String(slot));
  }

  function attempt(n) {
    return httpGetOnce(url).then(function (res) {
      if ((res.error || isRetryable(res.status, res.body)) && n < HTTP_RETRY) {
        return delay(HTTP_RETRY_DELAY_MS).then(function () {
          return attempt(n + 1);
        });
      }
      if (res.error) return { ok: false, error: res.error };
      if (res.status !== 200) return { ok: false, error: "HTTP " + res.status };

      var json;
      try {
        json = JSON.parse(res.body);
      } catch (e) {
        return { ok: false, error: "响应非有效 JSON" };
      }

      if (Number(json.status) !== 200) {
        return { ok: false, error: json.msg || "接口异常 status=" + json.status };
      }

      var d = json.data || {};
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
    });
  }

  return attempt(1);
}

function describe(index, item, st) {
  var pin =
    item.slot !== null && item.slot !== undefined
      ? " 📌" + item.slot
      : st && st.slot !== null && st.slot !== undefined
      ? " 📌" + st.slot
      : "";
  var head = "#" + (index + 1) + pin + " ";
  if (!st || !st.ok) return head + "❌ " + (st && st.error ? st.error : "未知错误");
  var extra = st.removed ? " (顶替 " + st.removed + ")" : "";
  return head + "✅ " + (st.cidr || "unknown") + " · " + st.action + extra;
}

function finish(title, content, ok) {
  if (typeof $done === "undefined") return;
  if (isSurgeFamily) {
    $done({
      title: title,
      content: content,
      icon: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
      "icon-color": ok ? "#059669" : "#DC2626",
    });
  } else {
    $done();
  }
}

(function main() {
  try {
    var tokens = parseTokenEntries(getArgumentTokens() || storeRead(TOKENS_KEY) || INLINE_TOKENS || "");
    if (tokens.length === 0) {
      notify(
        "咕咕云 po1 防火墙加白",
        "未配置 token",
        "模块参数 tokens / 存储 key po1fw_tokens / 脚本 INLINE_TOKENS 三选一填入 ctecsfw_ token"
      );
      finish("po1 加白：未配置 token", "请填入 ctecsfw_ token，多个用 , 或 | 分隔", false);
      return;
    }

    var cellular = onCellular();

    Promise.all(
      tokens.map(function (item, idx) {
        if (item.invalidError) {
          return Promise.resolve({ item: item, idx: idx, st: { ok: false, error: item.invalidError } });
        }
        return apiCall(item.token, item.slot).then(function (st) {
          return { item: item, idx: idx, st: st };
        });
      })
    )
      .then(function (results) {
        var okCount = 0;
        var exitIp = "?";
        var lines = [];
        var shouldNotify = false;

        for (var i = 0; i < results.length; i++) {
          var r = results[i];
          var st = r.st;
          var kvKey = STORE_PREFIX + i;
          if (st.ok) {
            okCount++;
            if (st.cidr) exitIp = st.cidr;
            var slotKey = r.item.slot !== null && r.item.slot !== undefined ? String(r.item.slot) : "-";
            var state = (st.cidr || "?") + "|1|" + slotKey;
            if (st.changed === 1 || storeRead(kvKey) !== state) {
              storeWrite(state, kvKey);
              shouldNotify = true;
            }
          } else {
            storeWrite("ERR|0|-", kvKey);
            shouldNotify = true;
          }
          lines.push(describe(i, r.item, st));
        }

        var allOk = okCount === results.length;
        var title =
          "po1 加白 " +
          okCount +
          "/" +
          results.length +
          " · 出口 " +
          exitIp +
          (cellular ? " 📶" : "");
        var content = lines.join("\n");

        if (shouldNotify || !allOk) {
          notify("咕咕云 po1 防火墙加白", title, content);
        }
        finish(title, content, allOk);
      })
      .catch(function (e) {
        var msg = String(e && e.message ? e.message : e);
        notify("咕咕云 po1 防火墙加白", "脚本异常", msg);
        finish("po1 加白：脚本异常", msg, false);
      });
  } catch (e) {
    var msg = String(e && e.message ? e.message : e);
    notify("咕咕云 po1 防火墙加白", "脚本异常", msg);
    finish("po1 加白：脚本异常", msg, false);
  }
})();
