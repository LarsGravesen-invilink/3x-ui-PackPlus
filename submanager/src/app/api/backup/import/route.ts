import { NextResponse } from "next/server";
import { db } from "@/db";
import {
  subscriptions,
  subscriptionKeys,
  remoteSources,
  accessLogs,
  subscriptionReports,
  settings,
} from "@/db/schema";
import { getSession } from "@/lib/auth";
import { eq } from "drizzle-orm";
import { isAccessResetMode } from "@/lib/accessReset";

export const dynamic = "force-dynamic";

function countEntries(value: unknown): number {
  return Array.isArray(value) ? value.length : 0;
}

function sourceStatus(value: unknown): "ok" | "error" | "pending" {
  return value === "ok" || value === "error" ? value : "pending";
}

export async function POST(req: Request) {
  const session = await getSession();
  if (!session) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  let backup: Record<string, unknown>;
  try {
    backup = await req.json();
  } catch {
    return NextResponse.json({ error: "Файл повреждён или не является JSON" }, { status: 400 });
  }

  if (!backup.version || !backup.data || typeof backup.data !== "object") {
    return NextResponse.json({ error: "Неверный формат файла бекапа" }, { status: 400 });
  }

  const data = backup.data as Record<string, unknown>;
  const backupSettings = Array.isArray(data.settings) ? data.settings : [];
  const backupSubscriptions = Array.isArray(data.subscriptions) ? data.subscriptions : [];
  const totalEntries = Math.max(
    1,
    backupSettings.length + backupSubscriptions.reduce((total, sub) => {
      if (!sub || typeof sub !== "object") return total + 1;
      const item = sub as Record<string, unknown>;
      return total + 1 + countEntries(item.keys) + countEntries(item.sources) + countEntries(item.logs) + countEntries(item.reports);
    }, 0)
  );

  const encoder = new TextEncoder();
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      const send = (event: Record<string, unknown>) => {
        controller.enqueue(encoder.encode(`${JSON.stringify(event)}\n`));
      };

      void (async () => {
        const steps: string[] = [];
        let completed = 0;
        const progress = (message: string, detail: string) => {
          send({
            type: "progress",
            progress: Math.min(99, Math.round((completed / totalEntries) * 99)),
            message,
            detail,
          });
        };
        const advance = (amount: number, message: string, detail: string) => {
          completed += amount;
          progress(message, detail);
        };

        try {
          progress("Подготовка восстановления...", "Проверка и подготовка данных");

          await db.transaction(async (tx) => {
            if (Array.isArray(data.settings)) {
              for (const entry of data.settings) {
                const setting = entry as Record<string, unknown>;
                const key = typeof setting.key === "string" ? setting.key : "";
                const value = typeof setting.value === "string" ? setting.value : "";
                if (!key) throw new Error("Бекап содержит настройку без ключа");

                const existing = await tx
                  .select()
                  .from(settings)
                  .where(eq(settings.key, key))
                  .limit(1);

                if (existing.length > 0) {
                  await tx.update(settings).set({ value }).where(eq(settings.key, key));
                } else {
                  await tx.insert(settings).values({ key, value });
                }
                advance(1, "Восстановление настроек", `Настройка ${completed} из ${totalEntries}`);
              }
              steps.push(`Настройки: ${data.settings.length}`);
            }

            if (Array.isArray(data.subscriptions)) {
              progress("Очистка текущих подписок...", "Удаление данных, которые будут заменены бекапом");
              await tx.delete(subscriptions);

              for (let subscriptionIndex = 0; subscriptionIndex < data.subscriptions.length; subscriptionIndex++) {
                const sub = data.subscriptions[subscriptionIndex] as Record<string, unknown>;
                const subKeys = Array.isArray(sub.keys) ? sub.keys : [];
                const subSources = Array.isArray(sub.sources) ? sub.sources : [];
                const subLogs = Array.isArray(sub.logs) ? sub.logs : [];
                const subReports = Array.isArray(sub.reports) ? sub.reports : [];
                const name = typeof sub.name === "string" && sub.name ? sub.name : `Подписка ${subscriptionIndex + 1}`;
                const restoredAccessResetMode = sub.accessResetMode ?? sub.access_reset_mode;

                const insertData = {
                  id: sub.id as string,
                  name,
                  title: typeof sub.title === "string" ? sub.title : "",
                  slug: sub.slug as string,
                  isActive: (sub.isActive ?? sub.is_active ?? true) as boolean,
                  createdAt: new Date((sub.createdAt ?? sub.created_at) as string),
                  updatedAt: new Date((sub.updatedAt ?? sub.updated_at) as string),
                  expiresAt: sub.expiresAt || sub.expires_at
                    ? new Date((sub.expiresAt ?? sub.expires_at) as string)
                    : null,
                  autoUpdateMinutes: (sub.autoUpdateMinutes ?? sub.auto_update_minutes ?? 60) as number,
                  clientUpdateHours: (sub.clientUpdateHours ?? sub.client_update_hours ?? 24) as number,
                  uniqueHits: (sub.uniqueHits ?? sub.unique_hits ?? 0) as number,
                  totalHits: (sub.totalHits ?? sub.total_hits ?? 0) as number,
                  accessResetMode: isAccessResetMode(restoredAccessResetMode)
                    ? restoredAccessResetMode
                    : "never",
                  accessResetAt: sub.accessResetAt || sub.access_reset_at
                    ? new Date((sub.accessResetAt ?? sub.access_reset_at) as string)
                    : null,
                  logoUrl: (sub.logoUrl ?? sub.logo_url ?? "") as string,
                  logoSize: (sub.logoSize ?? sub.logo_size ?? "medium") as string,
                  pageTitle: (sub.pageTitle ?? sub.page_title ?? "") as string,
                  whatsNew: (sub.whatsNew ?? sub.whats_new ?? "") as string,
                  pauseReason: (sub.pauseReason ?? sub.pause_reason ?? "") as string,
                  backupKeys: Array.isArray(sub.backupKeys ?? sub.backup_keys)
                    ? (sub.backupKeys ?? sub.backup_keys) as string[]
                    : [],
                  extraConfigsTitle: (sub.extraConfigsTitle ?? sub.extra_configs_title ?? "") as string,
                  extraConfigs: Array.isArray(sub.extraConfigs ?? sub.extra_configs)
                    ? (sub.extraConfigs ?? sub.extra_configs) as { name: string; key: string }[]
                    : [],
                  showExpiry: (sub.showExpiry ?? sub.show_expiry ?? true) as boolean,
                  showUpload: (sub.showUpload ?? sub.show_upload ?? false) as boolean,
                  showDownload: (sub.showDownload ?? sub.show_download ?? false) as boolean,
                  showTotal: (sub.showTotal ?? sub.show_total ?? false) as boolean,
                  totalTrafficGb: (sub.totalTrafficGb ?? sub.total_traffic_gb ?? 0) as number,
                  usedUploadGb: (sub.usedUploadGb ?? sub.used_upload_gb ?? 0) as number,
                  usedDownloadGb: (sub.usedDownloadGb ?? sub.used_download_gb ?? 0) as number,
                };

                await tx.insert(subscriptions).values(insertData);
                advance(1, "Восстановление подписок", `Подписка ${subscriptionIndex + 1} из ${data.subscriptions.length}: ${name}`);

                const keyBatchSize = 250;
                for (let offset = 0; offset < subKeys.length; offset += keyBatchSize) {
                  const batch = subKeys.slice(offset, offset + keyBatchSize).map((entry) => {
                    const key = entry as Record<string, unknown>;
                    return {
                      id: key.id as string,
                      subscriptionId: insertData.id,
                      keyValue: (key.keyValue ?? key.key_value) as string,
                      customName: (key.customName ?? key.custom_name ?? "") as string,
                      originalName: (key.originalName ?? key.original_name ?? "") as string,
                      sourceType: (key.sourceType ?? key.source_type ?? "manual") as string,
                      sourceUrl: (key.sourceUrl ?? key.source_url ?? "") as string,
                      isEnabled: (key.isEnabled ?? key.is_enabled ?? true) as boolean,
                      sortOrder: (key.sortOrder ?? key.sort_order ?? 0) as number,
                      createdAt: new Date((key.createdAt ?? key.created_at ?? Date.now()) as string | number),
                      keyFingerprint: (key.keyFingerprint ?? key.key_fingerprint ?? "") as string,
                    };
                  });
                  await tx.insert(subscriptionKeys).values(batch);
                  advance(batch.length, "Восстановление ключей", `Подписка «${name}»: ключи ${Math.min(offset + batch.length, subKeys.length)} из ${subKeys.length}`);
                }

                for (let sourceIndex = 0; sourceIndex < subSources.length; sourceIndex++) {
                  const source = subSources[sourceIndex] as Record<string, unknown>;
                  const status = sourceStatus(source.lastStatus ?? source.last_status);
                  await tx.insert(remoteSources).values({
                    id: source.id as string,
                    subscriptionId: insertData.id,
                    url: source.url as string,
                    lastFetchedAt: source.lastFetchedAt || source.last_fetched_at
                      ? new Date((source.lastFetchedAt ?? source.last_fetched_at) as string)
                      : null,
                    lastStatus: status,
                    selectedKeys: Array.isArray(source.selectedKeys ?? source.selected_keys)
                      ? (source.selectedKeys ?? source.selected_keys) as string[]
                      : [],
                    keyNames: ((source.keyNames ?? source.key_names) || {}) as Record<string, string>,
                    createdAt: new Date((source.createdAt ?? source.created_at ?? Date.now()) as string | number),
                  });
                  const statusLabel = status === "error" ? "ошибка сохранена" : status === "ok" ? "готов" : "ожидает";
                  advance(1, "Восстановление источников", `Подписка «${name}»: источник ${sourceIndex + 1} из ${subSources.length} — ${statusLabel}`);
                }

                const batchSize = 500;
                for (let offset = 0; offset < subLogs.length; offset += batchSize) {
                  const batch = subLogs.slice(offset, offset + batchSize).map((entry) => {
                    const log = entry as Record<string, unknown>;
                    return {
                      id: log.id as string,
                      subscriptionId: insertData.id,
                      ip: log.ip as string,
                      userAgent: (log.userAgent ?? log.user_agent ?? "") as string,
                      deviceName: (log.deviceName ?? log.device_name ?? "") as string,
                      deviceType: (log.deviceType ?? log.device_type ?? "") as string,
                      accessedAt: new Date((log.accessedAt ?? log.accessed_at ?? Date.now()) as string | number),
                    };
                  });
                  await tx.insert(accessLogs).values(batch);
                  advance(batch.length, "Восстановление журнала", `Подписка «${name}»: журнал ${Math.min(offset + batch.length, subLogs.length)} из ${subLogs.length}`);
                }

                for (const entry of subReports) {
                  const report = entry as Record<string, unknown>;
                  await tx.insert(subscriptionReports).values({
                    id: report.id as string,
                    subscriptionId: insertData.id,
                    message: report.message as string,
                    type: report.type === "renewal" ? "renewal" : "ordinary",
                    ip: (report.ip ?? "unknown") as string,
                    createdAt: new Date((report.createdAt ?? report.created_at ?? Date.now()) as string | number),
                    isRead: (report.isRead ?? report.is_read ?? false) as boolean,
                  });
                  advance(1, "Восстановление сообщений", `Подписка «${name}»: сообщение ${subReports.indexOf(entry) + 1} из ${subReports.length}`);
                }
              }
              steps.push(`Подписки: ${data.subscriptions.length}`);
            }
          });

          send({ type: "complete", progress: 100, message: "Все данные восстановлены!", steps });
        } catch (error) {
          const message = error instanceof Error ? error.message : "Неизвестная ошибка восстановления";
          send({ type: "error", message: `Ошибка восстановления: ${message}` });
        } finally {
          controller.close();
        }
      })();
    },
  });

  return new Response(stream, {
    headers: {
      "Content-Type": "application/x-ndjson; charset=utf-8",
      "Cache-Control": "no-store, no-transform",
      "X-Accel-Buffering": "no",
    },
  });
}
