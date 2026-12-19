/**
 * tg-relay — Cloudflare Worker-релей Telegram Bot API для Alertmanager.
 *
 * Зачем: прямой egress из кластера и LAN на https://api.telegram.org
 * заблокирован провайдером (TCP 80/443 timeout), а Cloudflare доступен.
 * Alertmanager v0.35.1 умеет telegram_configs.api_url — направляем его на
 * https://tg-relay.rupreht.ru, Worker проверяет relay-токен из пути и
 * проксирует запрос в Telegram с реальным токеном бота и chat id из секретов
 * Worker (в кластер реальный токен не попадает).
 *
 * Контракт:
 *   POST|GET /bot<RELAY_SECRET>/<method>  -> https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>
 *   - неверный/пустой токен в пути -> 403;
 *   - чужой путь -> 404; не POST/GET -> 405; нет env -> 500;
 *   - для sendMessage поле chat_id подменяется на TG_CHAT_ID, остальные поля
 *     (text, parse_mode, disable_notification, ...) уходят как есть;
 *   - прочие методы (getMe и т. п.) проксируются без изменений;
 *   - токены и тела сообщений не логируются, ответ Telegram возвращается с тем
 *     же статусом и телом; сетевая ошибка до Telegram -> 502.
 *
 * Dead-man switch (heartbeat от Watchdog Alertmanager):
 *   GET|POST /heartbeat  с заголовком `Authorization: Bearer <RELAY_SECRET>`
 *   - без/с неверным токеном -> 403, состояние не меняется;
 *   - POST обновляет отметку живости (lastSeen) и переставляет alarm; если
 *     ранее была тревога — отправляет в Telegram сообщение о восстановлении;
 *   - GET возвращает `{ok, lastSeen, stale, alerted}` (без секретов);
 *   - если heartbeat нет дольше HEARTBEAT_TIMEOUT_MS (5 минут), alarm отправляет
 *     ровно одну тревогу в Telegram; повторные alarm до восстановления не шлют
 *     сообщений (одно сообщение за инцидент).
 *   Состояние хранит Durable Object `Heartbeat` (binding HEARTBEAT, SQLite).
 *
 * Секреты Worker (wrangler secret put): RELAY_SECRET, TG_BOT_TOKEN, TG_CHAT_ID.
 * Пины: wrangler@4.176.0, compatibility_date 2026-12-18 (docs/versions.md).
 */

const encoder = new TextEncoder();

export const HEARTBEAT_TIMEOUT_MS = 5 * 60 * 1000;
const HEARTBEAT_OBJECT_NAME = "alertmanager";
const ALARM_TEXT =
  "🚨 Watchdog не приходил более 5 минут — Alertmanager или контур мониторинга недоступен.";
const RECOVERY_TEXT = "✅ Watchdog снова приходит — мониторинг восстановлен.";

function timingSafeEqual(a, b) {
  const left = encoder.encode(String(a));
  const right = encoder.encode(String(b));
  if (left.length !== right.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) {
    diff |= left[i] ^ right[i];
  }
  return diff === 0;
}

function jsonResponse(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function chatIdValue(raw) {
  return /^-?\d+$/.test(raw) ? Number(raw) : raw;
}

function bearerToken(request) {
  const header = request.headers.get("authorization") || "";
  const match = /^Bearer\s+(.+)$/i.exec(header);
  return match ? match[1] : "";
}

export class Heartbeat {
  constructor(state, env) {
    this.state = state;
    this.env = env;
  }

  async fetch(request) {
    const path = new URL(request.url).pathname;
    if (request.method === "GET" && path === "/status") {
      return jsonResponse(await this.status(), 200);
    }
    if (request.method === "POST" && path === "/ping") {
      await this.onHeartbeat();
      return jsonResponse(await this.status(), 200);
    }
    return jsonResponse({ ok: false, description: "not found" }, 404);
  }

  async status() {
    const lastSeen = (await this.state.storage.get("lastSeen")) ?? null;
    const alerted = Boolean(await this.state.storage.get("alerted"));
    const stale =
      lastSeen === null || Date.now() - lastSeen >= HEARTBEAT_TIMEOUT_MS;
    return { ok: true, lastSeen, stale, alerted };
  }

  async onHeartbeat() {
    const now = Date.now();
    const wasAlerted = Boolean(await this.state.storage.get("alerted"));
    await this.state.storage.put("lastSeen", now);
    await this.state.storage.setAlarm(now + HEARTBEAT_TIMEOUT_MS);
    if (wasAlerted) {
      try {
        await this.sendTelegram(RECOVERY_TEXT);
        await this.state.storage.put("alerted", false);
      } catch {
        // не смогли сообщить о восстановлении — повторим на следующем heartbeat
      }
    }
  }

  async alarm() {
    const now = Date.now();
    const lastSeen = (await this.state.storage.get("lastSeen")) ?? 0;
    const alerted = Boolean(await this.state.storage.get("alerted"));
    if (alerted) {
      return;
    }
    if (now - lastSeen >= HEARTBEAT_TIMEOUT_MS) {
      await this.sendTelegram(ALARM_TEXT);
      await this.state.storage.put("alerted", true);
      return;
    }
    await this.state.storage.setAlarm(lastSeen + HEARTBEAT_TIMEOUT_MS);
  }

  async sendTelegram(text) {
    const botToken = this.env.TG_BOT_TOKEN || "";
    const chatId = this.env.TG_CHAT_ID || "";
    if (!botToken || !chatId) {
      throw new Error("telegram not configured");
    }
    const res = await fetch(
      `https://api.telegram.org/bot${botToken}/sendMessage`,
      {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ chat_id: chatIdValue(chatId), text }),
      },
    );
    if (!res.ok) {
      throw new Error(`telegram status ${res.status}`);
    }
  }
}

export default {
  async fetch(request, env) {
    const relaySecret = env.RELAY_SECRET || "";
    const botToken = env.TG_BOT_TOKEN || "";
    const chatId = env.TG_CHAT_ID || "";
    if (!relaySecret || !botToken || !chatId) {
      return jsonResponse({ ok: false, description: "relay misconfigured" }, 500);
    }

    const url = new URL(request.url);

    if (url.pathname === "/heartbeat") {
      if (request.method !== "POST" && request.method !== "GET") {
        return jsonResponse({ ok: false, description: "method not allowed" }, 405);
      }
      if (!timingSafeEqual(bearerToken(request), relaySecret)) {
        return jsonResponse({ ok: false, description: "forbidden" }, 403);
      }
      if (!env.HEARTBEAT) {
        return jsonResponse(
          { ok: false, description: "heartbeat not configured" },
          500,
        );
      }
      const id = env.HEARTBEAT.idFromName(HEARTBEAT_OBJECT_NAME);
      const stub = env.HEARTBEAT.get(id);
      const target =
        request.method === "POST"
          ? "https://heartbeat/ping"
          : "https://heartbeat/status";
      return stub.fetch(new Request(target, { method: request.method }));
    }

    const match = /^\/bot([^/]+)\/([A-Za-z0-9_]+)$/.exec(url.pathname);
    if (!match) {
      return jsonResponse({ ok: false, description: "not found" }, 404);
    }
    const [, pathToken, method] = match;
    if (!timingSafeEqual(pathToken, relaySecret)) {
      return jsonResponse({ ok: false, description: "forbidden" }, 403);
    }

    if (request.method !== "POST" && request.method !== "GET") {
      return jsonResponse({ ok: false, description: "method not allowed" }, 405);
    }

    let body = null;
    if (request.method === "POST") {
      const raw = await request.text();
      if (method === "sendMessage") {
        let payload;
        try {
          payload = JSON.parse(raw);
        } catch {
          return jsonResponse({ ok: false, description: "invalid json body" }, 400);
        }
        if (payload === null || typeof payload !== "object" || Array.isArray(payload)) {
          return jsonResponse({ ok: false, description: "invalid json body" }, 400);
        }
        payload.chat_id = chatIdValue(chatId);
        body = JSON.stringify(payload);
      } else {
        body = raw.length > 0 ? raw : null;
      }
    }

    const target = `https://api.telegram.org/bot${botToken}/${method}${url.search}`;
    let upstream;
    try {
      upstream = await fetch(target, {
        method: request.method,
        headers: {
          "content-type": request.headers.get("content-type") || "application/json",
        },
        body,
      });
    } catch {
      return jsonResponse({ ok: false, description: "telegram unreachable" }, 502);
    }

    const payload = await upstream.arrayBuffer();
    return new Response(payload, {
      status: upstream.status,
      headers: {
        "content-type": upstream.headers.get("content-type") || "application/json; charset=utf-8",
      },
    });
  },
};
