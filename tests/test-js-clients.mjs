import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, "..");

const sharedJsPath = path.join(ROOT, "scripts/po1-firewall-whitelist.js");
const sharedJsCode = fs.readFileSync(sharedJsPath, "utf8");

function runSharedScript({ client, arg, store = {}, responses = [] }) {
  return new Promise((resolve) => {
    const requests = [];
    const notifications = [];
    let donePayload = undefined;
    let respIdx = 0;

    const sandbox = {
      console,
      Promise,
      setTimeout,
      clearTimeout,
      encodeURIComponent,
      decodeURIComponent,
      $argument: arg,
      $network: { v4: { primaryInterface: "en0" }, wifi: { ssid: "HomeWiFi" } },
      $done(val) {
        donePayload = val;
        resolve({ requests, notifications, store, donePayload });
      },
    };

    if (client === "qx") {
      sandbox.$prefs = {
        valueForKey: (k) => (k in store ? store[k] : null),
        setValueForKey: (v, k) => {
          store[k] = v;
          return true;
        },
      };
      sandbox.$notify = (title, subtitle, body) => notifications.push({ title, subtitle, body });
      sandbox.$task = {
        fetch(req) {
          requests.push(req);
          const next = responses[Math.min(respIdx++, responses.length - 1)];
          if (next.err) return Promise.reject(next.err);
          return Promise.resolve({ statusCode: next.status, body: next.body });
        },
      };
    } else {
      sandbox.$environment =
        client === "surge"
          ? { "surge-version": "5.12.0" }
          : client === "loon"
          ? { system: "iOS" }
          : { "shadowrocket-version": "2.2" };
      if (client === "loon") sandbox.$loon = "3.2.0";
      sandbox.$persistentStore = {
        read: (k) => (k in store ? store[k] : null),
        write: (v, k) => {
          store[k] = v;
          return true;
        },
      };
      sandbox.$notification = {
        post: (title, subtitle, body) => notifications.push({ title, subtitle, body }),
      };
      sandbox.$httpClient = {
        get(req, cb) {
          requests.push(req);
          const next = responses[Math.min(respIdx++, responses.length - 1)];
          if (next.err) cb(next.err, null, null);
          else cb(null, { status: next.status }, next.body);
        },
      };
    }

    vm.runInNewContext(sharedJsCode, sandbox, { filename: sharedJsPath });
  });
}

const okBodyExists = JSON.stringify({
  status: 200,
  msg: "当前公网 IP 已在白名单中，未新增或替换记录",
  data: {
    cidr: "203.0.113.10/32",
    action: "exists",
    mode: "fifo",
    slot: null,
    changed: 0,
    removed_cidr: "",
    entry_policy: "single_ip",
    prefix_length: 32,
  },
});

const okBodyAdded = JSON.stringify({
  status: 200,
  msg: "已加入白名单",
  data: {
    cidr: "203.0.113.11/32",
    action: "added",
    mode: "fifo",
    slot: null,
    changed: 1,
    removed_cidr: "198.51.100.5/32",
  },
});

async function main() {
  // 1. Surge first run: GET + timeout in seconds (15) + notify + panel output
  const surgeStore = {};
  const r1 = await runSharedScript({
    client: "surge",
    arg: "tokens=ctecsfw_test_token_1",
    store: surgeStore,
    responses: [{ status: 200, body: okBodyExists }],
  });
  assert.equal(r1.requests.length, 1);
  assert.equal(
    r1.requests[0].url,
    "https://www.guguyun.com/cany_tencentecs/firewall/whitelist?token=ctecsfw_test_token_1"
  );
  assert.equal(r1.requests[0].timeout, 15);
  assert.equal(r1.notifications.length, 1);
  assert.match(r1.donePayload.title, /203\.0\.113\.10\/32/);

  // 2. Surge repeat run with same IP & changed=0: silent (no notification)
  const r2 = await runSharedScript({
    client: "surge",
    arg: "tokens=ctecsfw_test_token_1",
    store: surgeStore,
    responses: [{ status: 200, body: okBodyExists }],
  });
  assert.equal(r2.notifications.length, 0);

  // 3. Surge IP changed -> notifies with removed_cidr
  const r3 = await runSharedScript({
    client: "surge",
    arg: "tokens=ctecsfw_test_token_1",
    store: surgeStore,
    responses: [{ status: 200, body: okBodyAdded }],
  });
  assert.equal(r3.notifications.length, 1);
  assert.match(r3.notifications[0].body, /顶替 198\.51\.100\.5\/32/);

  // 4. Loon timeout must be in milliseconds (15000)
  const rLoon = await runSharedScript({
    client: "loon",
    arg: "ctecsfw_test_loon@0",
    responses: [{ status: 200, body: okBodyExists }],
  });
  assert.equal(rLoon.requests[0].timeout, 15000);
  assert.match(rLoon.requests[0].url, /token=ctecsfw_test_loon&slot=0$/);

  // 5. Quantumult X reads from $prefs store & uses method GET with 15000ms timeout
  const rQx = await runSharedScript({
    client: "qx",
    arg: "",
    store: { po1fw_tokens: "ctecsfw_test_qx" },
    responses: [{ status: 200, body: okBodyExists }],
  });
  assert.equal(rQx.requests[0].method, "GET");
  assert.equal(rQx.requests[0].timeout, 15000);
  assert.equal(rQx.notifications.length, 1);

  // 6. Egern native ESM module
  const egernMod = await import(pathToFileURL(path.join(ROOT, "egern/po1-firewall-whitelist.js")).href);
  const egernStorage = new Map();
  const egernCalls = [];
  const egernNotifs = [];
  await egernMod.default({
    env: { tokens: "ctecsfw_test_egern" },
    device: { wifi: {}, cellular: { carrier: "CMCC", radio: "5G" } },
    storage: {
      get: (k) => egernStorage.get(k),
      set: (k, v) => egernStorage.set(k, v),
    },
    http: {
      async get(url, opts) {
        egernCalls.push({ url, opts });
        return { status: 200, async text() { return okBodyExists; } };
      },
    },
    notify: (n) => egernNotifs.push(n),
  });
  assert.equal(egernCalls.length, 1);
  assert.match(egernCalls[0].url, /token=ctecsfw_test_egern$/);
  assert.equal(egernNotifs.length, 1);
  assert.match(egernNotifs[0].subtitle, /📶/);

  // 7. Static audit of all client module files
  const moduleFiles = [
    "surge/po1-firewall-whitelist.sgmodule",
    "loon/po1-firewall-whitelist.plugin",
    "stash/po1-firewall-whitelist.stoverride",
    "shadowrocket/po1-firewall-whitelist.srmodule",
    "egern/po1-firewall-whitelist.yaml",
    "quantumultx/po1-firewall-whitelist.snippet",
  ];
  for (const rel of moduleFiles) {
    const text = fs.readFileSync(path.join(ROOT, rel), "utf8");
    assert.match(text, /www\.guguyun\.com/, `${rel} missing www.guguyun.com direct rule`);
    assert.match(text, /florianjsun\/po1fw/, `${rel} missing repo raw link`);
  }

  console.log("All JS client & module tests passed!");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
