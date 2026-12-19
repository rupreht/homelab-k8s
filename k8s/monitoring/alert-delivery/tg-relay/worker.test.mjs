// Юнит-тесты Worker `tg-relay` без Cloudflare и сети: запуск
//   node --test k8s/monitoring/alert-delivery/tg-relay/worker.test.mjs
// Подменяет globalThis.fetch и проверяет контракт из worker.js.

import test from "node:test";
import assert from "node:assert/strict";
import worker, { Heartbeat, HEARTBEAT_TIMEOUT_MS } from "./worker.js";

const ENV = {
  RELAY_SECRET: "rel-secret",
  TG_BOT_TOKEN: "123456:TEST_BOT_TOKEN",
  TG_CHAT_ID: "4242",
};

function request(path, init = {}) {
  return new Request(`https://tg-relay.rupreht.ru${path}`, init);
}

async function withMockFetch(handler, fn) {
  const original = globalThis.fetch;
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push({ url: String(url), init });
    return handler(String(url), init);
  };
  try {
    await fn(calls);
  } finally {
    globalThis.fetch = original;
  }
}

test("неверный relay-токен отклоняется с 403 и не ходит в Telegram", async () => {
  await withMockFetch(
    () => {
      throw new Error("upstream must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(
        request("/botwrong/sendMessage", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "x" }),
        }),
        ENV,
      );
      assert.equal(res.status, 403);
      assert.equal(calls.length, 0);
    },
  );
});

test("чужой путь возвращает 404", async () => {
  await withMockFetch(
    () => {
      throw new Error("upstream must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(request("/not-a-bot-path"), ENV);
      assert.equal(res.status, 404);
      assert.equal(calls.length, 0);
    },
  );
});

test("sendMessage подменяет chat_id на TG_CHAT_ID и ходит с токеном бота", async () => {
  await withMockFetch(
    () =>
      new Response(JSON.stringify({ ok: true, result: { message_id: 1 } }), {
        status: 200,
        headers: { "content-type": "application/json" },
      }),
    async (calls) => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/sendMessage`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "alert", parse_mode: "HTML" }),
        }),
        ENV,
      );
      assert.equal(res.status, 200);
      assert.equal(calls.length, 1);
      assert.equal(
        calls[0].url,
        `https://api.telegram.org/bot${ENV.TG_BOT_TOKEN}/sendMessage`,
      );
      const sent = JSON.parse(calls[0].init.body);
      assert.equal(sent.chat_id, 4242);
      assert.equal(sent.text, "alert");
      assert.equal(sent.parse_mode, "HTML");
    },
  );
});

test("getMe проксируется без тела и без изменений", async () => {
  await withMockFetch(
    () =>
      new Response(JSON.stringify({ ok: true, result: { id: 1 } }), {
        status: 200,
        headers: { "content-type": "application/json" },
      }),
    async (calls) => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/getMe`, { method: "GET" }),
        ENV,
      );
      assert.equal(res.status, 200);
      assert.equal(calls[0].url, `https://api.telegram.org/bot${ENV.TG_BOT_TOKEN}/getMe`);
      assert.equal(calls[0].init.body, null);
    },
  );
});

test("ошибка сети до Telegram возвращает 502", async () => {
  await withMockFetch(
    () => {
      throw new Error("network down");
    },
    async () => {
      const res = await worker.fetch(
        request(`/bot${ENV.RELAY_SECRET}/sendMessage`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: 1, text: "alert" }),
        }),
        ENV,
      );
      assert.equal(res.status, 502);
    },
  );
});

test("неполный env возвращает 500", async () => {
  const res = await worker.fetch(
    request(`/bot${ENV.RELAY_SECRET}/sendMessage`, { method: "POST", body: "{}" }),
    { RELAY_SECRET: ENV.RELAY_SECRET },
  );
  assert.equal(res.status, 500);
});

// --- heartbeat / dead-man switch ---

function createStorage(initial = {}) {
  const data = new Map(Object.entries(initial));
  let alarm = null;
  return {
    get alarm() {
      return alarm;
    },
    async get(key) {
      return data.get(key);
    },
    async put(key, value) {
      data.set(key, value);
    },
    async setAlarm(ts) {
      alarm = ts;
    },
  };
}

function heartbeatEnv(storage) {
  const object = new Heartbeat({ storage }, { ...ENV });
  return {
    ...ENV,
    HEARTBEAT: {
      idFromName: (name) => name,
      get: () => ({ fetch: (req) => object.fetch(req) }),
    },
  };
}

function okTelegram() {
  return new Response(JSON.stringify({ ok: true }), {
    status: 200,
    headers: { "content-type": "application/json" },
  });
}

const AUTH = { authorization: `Bearer ${ENV.RELAY_SECRET}` };

test("heartbeat без токена отклоняется с 403 и не меняет состояние", async () => {
  const storage = createStorage({ lastSeen: 111 });
  const env = heartbeatEnv(storage);
  await withMockFetch(
    () => {
      throw new Error("upstream must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(request("/heartbeat", { method: "POST" }), env);
      assert.equal(res.status, 403);
      assert.equal(calls.length, 0);
    },
  );
  assert.equal(await storage.get("lastSeen"), 111);
  assert.equal(storage.alarm, null);
});

test("heartbeat с неверным токеном отклоняется с 403 на GET и POST", async () => {
  const storage = createStorage({ lastSeen: 111 });
  const env = heartbeatEnv(storage);
  const resPost = await worker.fetch(
    request("/heartbeat", {
      method: "POST",
      headers: { authorization: "Bearer invalid" },
    }),
    env,
  );
  const resGet = await worker.fetch(
    request("/heartbeat", {
      method: "GET",
      headers: { authorization: "Bearer invalid" },
    }),
    env,
  );
  assert.equal(resPost.status, 403);
  assert.equal(resGet.status, 403);
  assert.equal(await storage.get("lastSeen"), 111);
  assert.equal(storage.alarm, null);
});

test("heartbeat с токеном обновляет lastSeen и не шлёт сообщений", async () => {
  const storage = createStorage();
  const env = heartbeatEnv(storage);
  await withMockFetch(
    () => {
      throw new Error("telegram must not be called");
    },
    async (calls) => {
      const res = await worker.fetch(
        request("/heartbeat", { method: "POST", headers: AUTH }),
        env,
      );
      assert.equal(res.status, 200);
      const body = await res.json();
      assert.equal(body.ok, true);
      assert.equal(body.stale, false);
      assert.equal(body.alerted, false);
      assert.equal(typeof body.lastSeen, "number");

      const getRes = await worker.fetch(request("/heartbeat", { headers: AUTH }), env);
      assert.equal(getRes.status, 200);
      const status = await getRes.json();
      assert.equal(status.stale, false);
      assert.equal(status.alerted, false);
      assert.equal(status.lastSeen, body.lastSeen);
      assert.equal(calls.length, 0);
    },
  );
  assert.ok(storage.alarm !== null);
});

test("alarm при молчании 5 минут шлёт ровно одну тревогу", async () => {
  const storage = createStorage({
    lastSeen: Date.now() - HEARTBEAT_TIMEOUT_MS - 1000,
  });
  const object = new Heartbeat({ storage }, { ...ENV });
  await withMockFetch(
    () => okTelegram(),
    async (calls) => {
      await object.alarm();
      assert.equal(calls.length, 1);
      assert.equal(
        calls[0].url,
        `https://api.telegram.org/bot${ENV.TG_BOT_TOKEN}/sendMessage`,
      );
      const sent = JSON.parse(calls[0].init.body);
      assert.equal(sent.chat_id, 4242);
      assert.match(sent.text, /Watchdog/);
      assert.equal(await storage.get("alerted"), true);

      await object.alarm();
      assert.equal(calls.length, 1);
    },
  );
});

test("возобновление heartbeat шлёт восстановление и сбрасывает alerted", async () => {
  const storage = createStorage({
    lastSeen: Date.now() - HEARTBEAT_TIMEOUT_MS - 1000,
    alerted: true,
  });
  const env = heartbeatEnv(storage);
  await withMockFetch(
    () => okTelegram(),
    async (calls) => {
      const res = await worker.fetch(
        request("/heartbeat", { method: "POST", headers: AUTH }),
        env,
      );
      assert.equal(res.status, 200);
      const body = await res.json();
      assert.equal(body.alerted, false);
      assert.equal(body.stale, false);
      assert.equal(calls.length, 1);
      const sent = JSON.parse(calls[0].init.body);
      assert.match(sent.text, /восстановлен/);

      const res2 = await worker.fetch(
        request("/heartbeat", { method: "POST", headers: AUTH }),
        env,
      );
      assert.equal(res2.status, 200);
      assert.equal(calls.length, 1);
    },
  );
});

test("GET /heartbeat отдаёт lastSeen, stale и alerted", async () => {
  const storage = createStorage({
    lastSeen: Date.now() - HEARTBEAT_TIMEOUT_MS - 1000,
    alerted: true,
  });
  const env = heartbeatEnv(storage);
  const res = await worker.fetch(request("/heartbeat", { headers: AUTH }), env);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.stale, true);
  assert.equal(body.alerted, true);
  assert.equal(typeof body.lastSeen, "number");
});
