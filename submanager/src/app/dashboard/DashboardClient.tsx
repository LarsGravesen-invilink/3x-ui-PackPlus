"use client";

import { useState, useEffect, useCallback, useRef, type TouchEvent } from "react";
import { useRouter } from "next/navigation";
import { adminFetch, fetchWithTimeout } from "@/lib/clientFetch";

interface Subscription {
  id: string;
  name: string;
  title: string;
  slug: string;
  isActive: boolean;
  createdAt: string;
  expiresAt: string | null;
  uniqueHits: number;
  totalHits: number;
  unreadReportCount: number;
  unreadOrdinaryCount: number;
  unreadRenewalCount: number;
}

interface Report {
  id: string;
  type: "ordinary" | "renewal";
  message: string;
  createdAt: string;
  ip?: string | null;
  isRead?: boolean;
}

export default function DashboardClient({ initialCfg }: { initialCfg: Record<string, string> }) {
  const [subs, setSubs] = useState<Subscription[]>([]);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState("");
  const [copied, setCopied] = useState<string | null>(null);
  const [extendModal, setExtendModal] = useState<Subscription | null>(null);
  const [extendType, setExtendType] = useState<"months" | "days" | "hours">("days");
  const [extendMonths, setExtendMonths] = useState(1);
  const [extendDays, setExtendDays] = useState(30);
  const [extendHours, setExtendHours] = useState(24);
  const [extendMinutes, setExtendMinutes] = useState(0);
  const [sysInfo, setSysInfo] = useState({ time: "—", cpu: "—", ram: "—", disk: "—" });
  const [showRestart, setShowRestart] = useState(false);
  const [telegramOpen, setTelegramOpen] = useState(false);
  const [telegramLoaded, setTelegramLoaded] = useState(false);
  const [telegramToken, setTelegramToken] = useState("");
  const [telegramChat, setTelegramChat] = useState("");
  const [telegramStatus, setTelegramStatus] = useState("Не настроен");
  const [telegramReachable, setTelegramReachable] = useState<boolean | null>(null);
  const [telegramChecks, setTelegramChecks] = useState<Array<"waiting" | "checking" | "success" | "failed">>(["waiting", "waiting", "waiting"]);
  const [telegramRetrySeconds, setTelegramRetrySeconds] = useState<number | null>(null);
  const [telegramSaving, setTelegramSaving] = useState(false);
  const [telegramFeedback, setTelegramFeedback] = useState("");
  const [telegramFocus, setTelegramFocus] = useState("");
  const telegramTokenEditedRef = useRef(false);
  const telegramChatEditedRef = useRef(false);
  const [restarting, setRestarting] = useState(false);
  const [pauseModal, setPauseModal] = useState<Subscription | null>(null);
  const [pauseReason, setPauseReason] = useState("");
  const [pauseWithBackup, setPauseWithBackup] = useState(false);
  const [pauseBackupKeys, setPauseBackupKeys] = useState("");
  const [pauseMsg, setPauseMsg] = useState("");
  const [reportSub, setReportSub] = useState<Subscription | null>(null);
  const [reports, setReports] = useState<Report[]>([]);
  const [reportsLoading, setReportsLoading] = useState(false);
  const [reportsError, setReportsError] = useState("");
  const [newOnly, setNewOnly] = useState(false);
  const [deleteReport, setDeleteReport] = useState<Report | null>(null);
  const pauseInputRef = { current: null as HTMLInputElement | null };
  const router = useRouter();
  const subsRequestRef = useRef({ inFlight: false, lastStartedAt: 0, sequence: 0 });
  const dashboardMountedRef = useRef(true);
  const mainScrollRef = useRef<HTMLElement>(null);
  const pullStartRef = useRef<{ x: number; y: number } | null>(null);
  const pullDistanceRef = useRef(0);
  const [pullDistance, setPullDistance] = useState(0);
  const [pullRefreshing, setPullRefreshing] = useState(false);

  const openTelegram = async () => {
    setTelegramOpen(true);
    if (telegramLoaded) return;
    try {
      const response = await adminFetch("/api/telegram/settings", { cache: "no-store" });
      if (!response.ok) throw new Error();
      const data = await response.json();
      if (!telegramTokenEditedRef.current) setTelegramToken(data.token || "");
      if (!telegramChatEditedRef.current) setTelegramChat(data.chat || "");
      if (!telegramTokenEditedRef.current && !telegramChatEditedRef.current) {
        setTelegramStatus(data.status || "Проверьте данные");
        setTelegramFeedback(data.detail || "");
      }
      setTelegramLoaded(true);
    } catch { setTelegramStatus("Проверьте данные"); }
  };
  useEffect(() => {
    if (!telegramOpen) return;
    let stopped = false;
    let wake: (() => void) | null = null;
    const controllers = new Set<AbortController>();
    const wait = (ms: number) => new Promise<void>((resolve) => {
      const timer = window.setTimeout(() => { wake = null; resolve(); }, ms);
      wake = () => { window.clearTimeout(timer); wake = null; resolve(); };
    });
    const check = async (index: number): Promise<boolean> => {
      const controller = new AbortController();
      controllers.add(controller);
      setTelegramChecks((current) => current.map((state, i) => i === index ? "checking" : state));
      let reachable = false;
      try {
        const response = await adminFetch("/api/telegram/settings?ping=1", { cache: "no-store", signal: controller.signal });
        if (!response.ok) throw new Error("Ping failed");
        const result = await response.json();
        reachable = result.reachable === true;
      } catch { /* An unreachable API is a failed check. */ }
      finally { controllers.delete(controller); }
      if (!stopped) setTelegramChecks((current) => current.map((state, i) => i === index ? (reachable ? "success" : "failed") : state));
      return reachable;
    };
    const monitor = async () => {
      while (!stopped) {
        setTelegramRetrySeconds(null);
        setTelegramChecks(["waiting", "waiting", "waiting"]);
        const checks: Promise<boolean>[] = [];
        for (let i = 0; i < 3 && !stopped; i++) {
          checks.push(check(i));
          if (i < 2) await wait(2000);
        }
        const results = await Promise.all(checks);
        if (stopped) break;
        if (results.some(Boolean)) {
          setTelegramReachable(true);
          await wait(2000);
        } else {
          setTelegramReachable(false);
          for (let seconds = 5; seconds > 0 && !stopped; seconds--) {
            setTelegramRetrySeconds(seconds);
            await wait(1000);
          }
          if (!stopped) setTelegramReachable(null);
        }
      }
    };
    void monitor();
    return () => {
      stopped = true;
      wake?.();
      for (const controller of controllers) controller.abort();
      setTelegramReachable(null);
      setTelegramRetrySeconds(null);
      setTelegramChecks(["waiting", "waiting", "waiting"]);
    };
  }, [telegramOpen]);
  const saveTelegram = async () => {
    setTelegramSaving(true);
    setTelegramFeedback("");
    try {
      const response = await adminFetch("/api/telegram/settings", {
        method: "PUT", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ token: telegramToken, chat: telegramChat, origin: window.location.origin }),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || "Не удалось сохранить настройки");
      setTelegramStatus(data.status);
      setTelegramFeedback(data.detail ? `Настройки бота сохранены. ${data.detail}` : "Настройки бота сохранены");
    } catch (error) {
      setTelegramStatus("Проверьте данные");
      setTelegramFeedback(error instanceof Error ? error.message : "Проверьте токен и доступ к Telegram API с Вашего сервера");
    } finally { setTelegramSaving(false); }
  };

  const loadSubs = useCallback(async (force = true) => {
    const requestState = subsRequestRef.current;
    const now = Date.now();
    if (requestState.inFlight || (!force && now - requestState.lastStartedAt < 10_000)) return;
    requestState.inFlight = true;
    requestState.lastStartedAt = now;
    const sequence = ++requestState.sequence;
    try {
      const res = await fetchWithTimeout("/api/subscriptions", { cache: "no-store" });
      if (res.status === 401) {
        router.push("/");
        return;
      }
      if (!res.ok) throw new Error(`Subscriptions request failed: ${res.status}`);
      const data: unknown = await res.json();
      if (!Array.isArray(data)) throw new Error("Subscriptions response is not an array");
      if (dashboardMountedRef.current && sequence === subsRequestRef.current.sequence) {
        setSubs(data as Subscription[]);
        setLoadError("");
      }
    } catch {
      if (dashboardMountedRef.current && sequence === subsRequestRef.current.sequence) {
        setLoadError("Не удалось загрузить данные. Проверьте подключение и повторите попытку.");
      }
    } finally {
      requestState.inFlight = false;
      if (dashboardMountedRef.current) setLoading(false);
    }
  }, [router]);

  useEffect(() => {
    dashboardMountedRef.current = true;
    void loadSubs();
    return () => {
      dashboardMountedRef.current = false;
    };
  }, [loadSubs]);

  useEffect(() => {
    const refreshIfVisible = () => {
      if (document.visibilityState === "visible") void loadSubs(false);
    };
    window.addEventListener("focus", refreshIfVisible);
    document.addEventListener("visibilitychange", refreshIfVisible);
    const interval = window.setInterval(refreshIfVisible, 10_000);
    return () => {
      window.removeEventListener("focus", refreshIfVisible);
      document.removeEventListener("visibilitychange", refreshIfVisible);
      window.clearInterval(interval);
    };
  }, [loadSubs]);

  // Live system info polling
  useEffect(() => {
    let active = true;
    let inFlight = false;
    const load = async () => {
      if (inFlight) return;
      inFlight = true;
      try {
        const response = await fetchWithTimeout("/api/system", { cache: "no-store" });
        if (!response.ok) return;
        const data = await response.json();
        if (active) setSysInfo(data);
      } catch {
        // Keep the last successful snapshot visible.
      } finally {
        inFlight = false;
      }
    };
    load();
    const interval = setInterval(load, 1000);
    return () => {
      active = false;
      clearInterval(interval);
    };
  }, []);

  const handlePullStart = (event: TouchEvent<HTMLElement>) => {
    const target = event.target as HTMLElement;
    if (event.touches.length !== 1 || mainScrollRef.current?.scrollTop !== 0 || target.closest("button, a, input, textarea, select, [role='button']")) {
      pullStartRef.current = null;
      return;
    }
    const touch = event.touches[0];
    pullStartRef.current = { x: touch.clientX, y: touch.clientY };
  };

  const handlePullMove = (event: TouchEvent<HTMLElement>) => {
    const start = pullStartRef.current;
    if (!start || event.touches.length !== 1 || (mainScrollRef.current?.scrollTop ?? 0) > 0 || pullRefreshing) return;
    const touch = event.touches[0];
    const deltaX = touch.clientX - start.x;
    const deltaY = touch.clientY - start.y;
    if (deltaY <= 8 || Math.abs(deltaX) >= deltaY * 0.65) {
      if (Math.abs(deltaX) > 10 || deltaY < -4) pullStartRef.current = null;
      return;
    }
    event.preventDefault();
    const distance = Math.min(104, deltaY * 0.45);
    pullDistanceRef.current = distance;
    setPullDistance(distance);
  };

  const handlePullEnd = async () => {
    const shouldRefresh = pullDistanceRef.current >= 68 && !pullRefreshing;
    pullStartRef.current = null;
    pullDistanceRef.current = 0;
    setPullDistance(0);
    if (!shouldRefresh) return;
    setPullRefreshing(true);
    await loadSubs(true);
    setPullRefreshing(false);
  };

  const getSubUrl = (slug: string) => `${window.location.origin}/api/sub/${slug}`;

  const copyLink = async (slug: string) => {
    await navigator.clipboard.writeText(getSubUrl(slug));
    setCopied(slug);
    setTimeout(() => setCopied(null), 2000);
  };

  const handlePauseClick = async (sub: Subscription) => {
    if (!sub.isActive) {
      // Resume — restore the exact pre-pause state.
      // Keys and all their settings (custom names, order, enabled) are
      // left completely untouched; regular scheduled auto-update keeps
      // running on its own via cron.
      await adminFetch(`/api/subscriptions/${sub.id}`, {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ isActive: true, pauseReason: "", backupKeys: [] }),
      });
      setPauseMsg("Подписка возобновлена");
      setTimeout(() => setPauseMsg(""), 5000);
      loadSubs();
      return;
    }
    // Show pause modal
    setPauseReason("");
    setPauseWithBackup(false);
    setPauseBackupKeys("");
    setPauseModal(sub);
  };

  const confirmPause = async () => {
    if (!pauseModal) return;
    const keys = pauseWithBackup ? pauseBackupKeys.split(",").map(k => k.trim()).filter(Boolean) : [];
    await adminFetch(`/api/subscriptions/${pauseModal.id}`, {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isActive: false, pauseReason: pauseReason || "Подписка приостановлена", backupKeys: keys }),
    });
    setPauseModal(null);
    setPauseMsg("Подписка приостановлена");
    setTimeout(() => setPauseMsg(""), 3000);
    loadSubs();
  };

  const insertEmoji = (emoji: string) => {
    const input = pauseInputRef.current;
    if (input) {
      const start = input.selectionStart || 0;
      const end = input.selectionEnd || 0;
      const val = pauseReason;
      setPauseReason(val.slice(0, start) + emoji + val.slice(end));
      setTimeout(() => { input.focus(); input.setSelectionRange(start + emoji.length, start + emoji.length); }, 0);
    } else {
      setPauseReason(pauseReason + emoji);
    }
  };

  const deleteSub = async (id: string, name: string) => {
    if (!confirm(`Удалить подписку "${name}"?`)) return;
    await adminFetch(`/api/subscriptions/${id}`, { method: "DELETE" });
    loadSubs();
  };

  const extendSubscription = async () => {
    if (!extendModal) return;
    const newExpiry = new Date();
    switch (extendType) {
      case "months": newExpiry.setMonth(newExpiry.getMonth() + extendMonths); break;
      case "days": newExpiry.setDate(newExpiry.getDate() + extendDays); break;
      case "hours": newExpiry.setHours(newExpiry.getHours() + extendHours); newExpiry.setMinutes(newExpiry.getMinutes() + extendMinutes); break;
    }
    const response = await adminFetch(`/api/subscriptions/${extendModal.id}`, {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ expiresAt: newExpiry.toISOString(), isActive: true }),
    });
    if (!response.ok) return;
    setExtendModal(null);
    loadSubs();
  };

  const openReports = async (sub: Subscription) => {
    setReportSub(sub);
    setReportsLoading(true);
    setReportsError("");
    const unread = sub.unreadReportCount > 0;
    setNewOnly(unread);
    try {
      const response = await adminFetch(`/api/subscriptions/${sub.id}/reports`, { cache: "no-store" });
      if (!response.ok) throw new Error();
      const data = await response.json();
      const list: Report[] = Array.isArray(data.reports) ? data.reports : [];
      setReports(list.sort((a, b) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime()));
      if (unread) {
        const marked = await adminFetch(`/api/subscriptions/${sub.id}/reports`, {
          method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ markRead: true }),
        });
        if (!marked.ok) throw new Error();
        setReports(current => current.map(report => ({ ...report, isRead: true })));
        setSubs(current => current.map(item => item.id === sub.id ? { ...item, unreadReportCount: 0, unreadOrdinaryCount: 0, unreadRenewalCount: 0 } : item));
      }
    } catch { setReportsError("Не удалось загрузить сообщения. Попробуйте ещё раз."); }
    finally { setReportsLoading(false); }
  };

  const confirmDeleteReport = async () => {
    if (!reportSub || !deleteReport) return;
    try {
      const response = await adminFetch(`/api/subscriptions/${reportSub.id}/reports/${deleteReport.id}`, { method: "DELETE" });
      if (!response.ok) throw new Error();
      setReports(current => current.filter(report => report.id !== deleteReport.id));
      setDeleteReport(null);
    } catch { setReportsError("Не удалось удалить сообщение."); setDeleteReport(null); }
  };

  const logout = async () => {
    await adminFetch("/api/auth/logout", { method: "POST" });
    router.push("/");
  };

  const isExpired = (expiresAt: string | null) => !!expiresAt && new Date(expiresAt) < new Date();

  const getTimeRemaining = (expiresAt: string) => {
    const now = new Date().getTime();
    const exp = new Date(expiresAt).getTime();
    const diff = exp - now;
    if (diff <= 0) return "Истекла";
    const days = Math.floor(diff / (1000 * 60 * 60 * 24));
    const hours = Math.floor((diff % (1000 * 60 * 60 * 24)) / (1000 * 60 * 60));
    if (days > 0) return `${days} д. ${hours} ч.`;
    return `${hours} ч.`;
  };

  if (loading) {
    return (
      <div className="min-h-screen flex items-center justify-center">
        <div className="w-8 h-8 border-2 border-accent-500 border-t-transparent rounded-full animate-spin" />
      </div>
    );
  }

  return (
    <div className="h-svh max-h-svh bg-graphite-950 flex flex-col overflow-hidden overscroll-none">
      {/* System status bar */}
      <div className="shrink-0 bg-graphite-950 border-b border-graphite-800/50 px-4 sm:px-6 lg:px-8 pt-[max(env(safe-area-inset-top),8px)] pb-1">
        <div className="max-w-[1600px] w-full mx-auto flex items-center justify-center gap-4 h-7 text-[10px] text-graphite-500 font-mono">
          <span>🕐 {sysInfo.time}</span>
          <span>CPU {sysInfo.cpu}</span>
          <span>RAM {sysInfo.ram}</span>
          <span>SSD {sysInfo.disk}</span>
        </div>
      </div>
      <header className="shrink-0 z-40 bg-graphite-950/80 backdrop-blur-xl border-b border-graphite-800">
        <div className="max-w-[1600px] mx-auto px-4 sm:px-8 lg:px-10 h-16 flex items-center justify-between">
          <div className="flex items-center gap-3">
            <div className="w-8 h-8 rounded-lg bg-gradient-to-br from-accent-500 to-accent-700 flex items-center justify-center">
              <svg className="w-4 h-4 text-white" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                <path strokeLinecap="round" strokeLinejoin="round" d="M12 15v2m-6 4h12a2 2 0 002-2v-6a2 2 0 00-2-2H6a2 2 0 00-2 2v6a2 2 0 002 2zm10-10V7a4 4 0 00-8 0v4h8z" />
              </svg>
            </div>
            <h1 className="text-lg font-semibold text-graphite-100">{initialCfg.headerTitle || "SubManager"}</h1>
          </div>
          <div className="flex items-center gap-3">
            <button onClick={openTelegram} className="text-graphite-400 hover:text-accent-400 transition-colors" title="Настройка Telegram bot" aria-label="Настройка Telegram bot">
              <svg className="w-5 h-5" viewBox="0 0 24 24" fill="currentColor"><path d="M21.6 4.3a1.2 1.2 0 0 0-1.3-.2L2.8 10.9c-1 .4-1 1.2 0 1.5l4.5 1.5 1.7 5.2c.3.8.8 1 1.4.4l2.5-2.4 4.5 3.3c.8.5 1.3.2 1.5-.7l3-14.1c.2-.6 0-1.1-.3-1.3ZM9 13.5l9.6-6.2-7.4 7.9-.4 2.4L9 13.5Z"/></svg>
            </button>
            <button onClick={() => router.push("/dashboard/settings")} className="text-graphite-400 hover:text-graphite-200 text-sm transition-colors flex items-center gap-1.5" title="Настройки">
              <svg className="w-5 h-5" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                <path strokeLinecap="round" strokeLinejoin="round" d="M10.325 4.317c.426-1.756 2.924-1.756 3.35 0a1.724 1.724 0 002.573 1.066c1.543-.94 3.31.826 2.37 2.37a1.724 1.724 0 001.066 2.573c1.756.426 1.756 2.924 0 3.35a1.724 1.724 0 00-1.066 2.573c.94 1.543-.826 3.31-2.37 2.37a1.724 1.724 0 00-2.573 1.066c-.426 1.756-2.924 1.756-3.35 0a1.724 1.724 0 00-2.573-1.066c-1.543.94-3.31-.826-2.37-2.37a1.724 1.724 0 00-1.066-2.573c-1.756-.426-1.756-2.924 0-3.35a1.724 1.724 0 001.066-2.573c-.94-1.543.826-3.31 2.37-2.37.996.608 2.296.07 2.572-1.065z" />
                <path strokeLinecap="round" strokeLinejoin="round" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z" />
              </svg>
            </button>
            <button onClick={logout} className="text-graphite-400 hover:text-graphite-200 text-sm transition-colors flex items-center gap-1.5">
              <svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M17 16l4-4m0 0l-4-4m4 4H7m6 4v1a3 3 0 01-3 3H6a3 3 0 01-3-3V7a3 3 0 013-3h4a3 3 0 013 3v1" /></svg>
              Выход
            </button>
            <button onClick={() => setShowRestart(true)} className="text-graphite-400 hover:text-red-400 text-sm transition-colors flex items-center gap-1.5" title="Перезапуск сервиса">
              <svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M4 4v5h.582m15.356 2A8.001 8.001 0 004.582 9m0 0H9m11 11v-5h-.581m0 0a8.003 8.003 0 01-15.357-2m15.357 2H15" /></svg>
            </button>
          </div>
        </div>
      </header>

      <main
        ref={mainScrollRef}
        className="relative flex-1 min-h-0 overflow-y-auto overscroll-contain max-w-[1600px] w-full mx-auto px-4 sm:px-8 lg:px-10 py-6 sm:py-10"
        onTouchStart={handlePullStart}
        onTouchMove={handlePullMove}
        onTouchEnd={handlePullEnd}
        onTouchCancel={handlePullEnd}
      >
        {(pullDistance > 0 || pullRefreshing) && (
          <div
            className="pointer-events-none sticky top-0 z-30 mx-auto -mb-8 flex h-8 w-8 items-center justify-center rounded-full border border-accent-500/30 bg-graphite-900/95 text-accent-400 shadow-lg shadow-accent-500/10 backdrop-blur"
            style={{ opacity: pullRefreshing ? 1 : Math.min(1, pullDistance / 36) }}
            aria-hidden="true"
          >
            <svg className={`h-4 w-4 ${pullRefreshing ? "animate-spin" : pullDistance >= 68 ? "rotate-180" : ""}`} fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
              <path strokeLinecap="round" strokeLinejoin="round" d="M12 5v14m0 0l-5-5m5 5l5-5" />
            </svg>
          </div>
        )}
        <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4 mb-8">
          <div>
            <h2 className="text-2xl font-bold text-graphite-50">Мои подписки</h2>
            <p className="text-graphite-400 text-sm mt-1">{subs.length === 0 ? "Нет созданных подписок" : `Всего: ${subs.length}`}</p>
          </div>
          <button onClick={() => router.push("/dashboard/create")} className="inline-flex w-full sm:w-auto mx-auto sm:mx-0 items-center justify-center gap-2 bg-graphite-700/70 hover:bg-graphite-700 sm:bg-gradient-to-r sm:from-accent-500 sm:to-accent-600 sm:hover:from-accent-600 sm:hover:to-accent-700 text-white font-bold text-base px-5 sm:px-7 py-3 sm:py-3.5 rounded-xl transition-all shadow-[0_0_18px_rgba(59,130,246,0.22)] sm:shadow-lg sm:shadow-accent-500/20 sm:hover:shadow-accent-500/30">
            <svg className="w-5 h-5" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M12 4v16m8-8H4" /></svg>
            Создать подписку
          </button>
        </div>
        {loadError && (
          <div className="mb-6 flex flex-col gap-3 rounded-xl border border-red-500/20 bg-red-500/10 px-4 py-3 text-sm text-red-300 sm:flex-row sm:items-center sm:justify-between">
            <span>{loadError}</span>
            <button type="button" onClick={() => void loadSubs(true)} className="shrink-0 rounded-lg border border-red-400/30 px-3 py-1.5 font-medium text-red-200 transition-colors hover:bg-red-500/10">
              Повторить
            </button>
          </div>
        )}

        {subs.length === 0 ? (
          <div className="text-center py-20 animate-fade-in">
            <div className="w-16 h-16 mx-auto mb-4 rounded-2xl bg-graphite-900 border border-graphite-800 flex items-center justify-center">
              <svg className="w-8 h-8 text-graphite-600" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={1.5}><path strokeLinecap="round" strokeLinejoin="round" d="M19 11H5m14 0a2 2 0 012 2v6a2 2 0 01-2 2H5a2 2 0 01-2-2v-6a2 2 0 012-2m14 0V9a2 2 0 00-2-2M5 11V9a2 2 0 012-2m0 0V5a2 2 0 012-2h6a2 2 0 012 2v2M7 7h10" /></svg>
            </div>
            <h3 className="text-graphite-300 text-lg font-medium">Нет подписок</h3>
            <p className="text-graphite-500 text-sm mt-1">Создайте первую подписку для начала работы</p>
          </div>
        ) : (
          <div className="grid gap-4">
            {subs.map((sub, i) => {
              const expired = isExpired(sub.expiresAt);
              return (
                <div key={sub.id} className={`bg-graphite-900 border rounded-2xl p-5 transition-all animate-fade-in group ${expired ? "border-red-500/50 bg-red-500/5" : !sub.isActive ? "border-graphite-700 opacity-60" : "border-graphite-800 hover:border-graphite-700"}`} style={{ animationDelay: `${i * 50}ms` }}>
                  <div className="flex flex-col lg:flex-row lg:items-center gap-4">
                    <div className="flex-1 min-w-0">
                      <div className="flex items-center gap-3 mb-2">
                        <h3 className={`text-lg font-semibold truncate ${expired ? "text-red-400" : "text-graphite-100"}`}>{sub.name}</h3>
                        {expired ? <span className="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium bg-red-500/20 text-red-400 border border-red-500/30">Истекла</span> : !sub.isActive ? <span className="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium bg-graphite-700 text-graphite-400">Приостановлена</span> : <span className="inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium bg-emerald-500/10 text-emerald-400 border border-emerald-500/20">Активна</span>}
                      </div>
                      {sub.title && <p className="text-graphite-400 text-sm mb-2 truncate">{sub.title}</p>}
                      <div className="flex items-center gap-4 text-xs text-graphite-500">
                        <span className="flex items-center gap-1"><svg className="w-3.5 h-3.5" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z" /><path strokeLinecap="round" strokeLinejoin="round" d="M2.458 12C3.732 7.943 7.523 5 12 5c4.478 0 8.268 2.943 9.542 7-1.274 4.057-5.064 7-9.542 7-4.477 0-8.268-2.943-9.542-7z" /></svg>{sub.uniqueHits} уник. / {sub.totalHits} всего</span>
                        {sub.expiresAt && <span className={expired ? "text-red-400" : ""}>{expired ? "Истекла: " : "Осталось: "}{expired ? new Date(sub.expiresAt).toLocaleDateString("ru-RU") : getTimeRemaining(sub.expiresAt)}</span>}
                      </div>
                    </div>

                    <div className="flex items-center gap-2 flex-shrink-0 flex-wrap">
                      {expired && <button onClick={() => setExtendModal(sub)} className="inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium bg-emerald-500/10 text-emerald-400 border border-emerald-500/20 hover:bg-emerald-500/20 transition-all"><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M12 8v4l3 3m6-3a9 9 0 11-18 0 9 9 0 0118 0z" /></svg>Продлить</button>}
                      <button onClick={() => copyLink(sub.slug)} className={`inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium transition-all ${copied === sub.slug ? "bg-emerald-500/10 text-emerald-400 border border-emerald-500/20" : "bg-graphite-800 text-graphite-300 hover:text-accent-400 border border-graphite-700 hover:border-accent-500/30"}`} title="Копировать ссылку">{copied === sub.slug ? <><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M5 13l4 4L19 7" /></svg><span className="hidden sm:inline">Скопировано</span></> : <><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M8 5H6a2 2 0 00-2 2v12a2 2 0 002 2h10a2 2 0 002-2v-1M8 5a2 2 0 002 2h2a2 2 0 002-2M8 5a2 2 0 012-2h2a2 2 0 012 2m0 0h2a2 2 0 012 2v3m2 4H10m0 0l3-3m-3 3l3 3" /></svg><span className="hidden sm:inline">Ссылка</span></>}</button>
                      <button onClick={() => router.push(`/dashboard/edit/${sub.id}`)} className="inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium bg-graphite-800 text-graphite-300 hover:text-accent-400 border border-graphite-700 hover:border-accent-500/30 transition-all" title="Редактировать"><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M11 5H6a2 2 0 00-2 2v11a2 2 0 002 2h11a2 2 0 002-2v-5m-1.414-9.414a2 2 0 112.828 2.828L11.828 15H9v-2.828l8.586-8.586z" /></svg><span className="hidden sm:inline">Изменить</span></button>
                      {!expired && <button onClick={() => handlePauseClick(sub)} className={`inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium border transition-all ${sub.isActive ? "bg-graphite-800 text-yellow-400 border-graphite-700 hover:border-yellow-500/30" : "bg-emerald-500/10 text-emerald-400 border-emerald-500/20 hover:bg-emerald-500/20"}`} title={sub.isActive ? "Приостановить" : "Возобновить"}>{sub.isActive ? <svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M10 9v6m4-6v6m7-3a9 9 0 11-18 0 9 9 0 0118 0z" /></svg> : <svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M14.752 11.168l-3.197-2.132A1 1 0 0010 9.87v4.263a1 1 0 001.555.832l3.197-2.132a1 1 0 000-1.664z" /><path strokeLinecap="round" strokeLinejoin="round" d="M21 12a9 9 0 11-18 0 9 9 0 0118 0z" /></svg>}</button>}
                      <button onClick={() => deleteSub(sub.id, sub.name)} className="inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium bg-graphite-800 text-red-400 border border-graphite-700 hover:border-red-500/30 hover:bg-red-500/10 transition-all" title="Удалить"><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M19 7l-.867 12.142A2 2 0 0116.138 21H7.862a2 2 0 01-1.995-1.858L5 7m5 4v6m4-6v6m1-10V4a1 1 0 00-1-1h-4a1 1 0 00-1 1v3M4 7h16" /></svg></button>
                       <button onClick={() => { const url = getSubUrl(sub.slug); if (navigator.share) navigator.share({ title: sub.name, text: sub.title || sub.name, url }).catch(() => {}); }} className="sm:hidden inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium bg-graphite-800 text-accent-400 border border-graphite-700 hover:border-accent-500/30 transition-all" title="Поделиться"><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M3 8l7.89 5.26a2 2 0 002.22 0L21 8M5 19h14a2 2 0 002-2V7a2 2 0 00-2-2H5a2 2 0 00-2 2v10a2 2 0 002 2z" /></svg></button>
                       <button onClick={() => openReports(sub)} className={`relative inline-flex items-center gap-1.5 px-3.5 py-2.5 rounded-xl text-sm font-medium border transition-all ${sub.unreadRenewalCount > 0 ? "bg-red-500/10 text-red-400 border-red-500/30 hover:bg-red-500/20" : sub.unreadOrdinaryCount > 0 ? "bg-yellow-500/10 text-yellow-400 border-yellow-500/30 hover:bg-yellow-500/20" : "bg-graphite-800 text-graphite-400 border-graphite-700 hover:text-graphite-200"}`} title="Сообщения о проблемах"><svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M7 8h10M7 12h6m-8 8l2.5-3H19a2 2 0 002-2V5a2 2 0 00-2-2H5a2 2 0 00-2 2v10a2 2 0 002 2v3z" /></svg>{sub.unreadReportCount > 0 && <span className={`min-w-5 rounded-full px-1.5 text-center text-xs text-white ${sub.unreadRenewalCount > 0 ? "bg-red-500" : "bg-yellow-500"}`}>{sub.unreadReportCount}</span>}</button>
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </main>

      {telegramOpen && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/70 backdrop-blur-sm p-4">
          <div className="w-full max-w-md rounded-2xl border border-accent-500/20 bg-graphite-900 p-6 shadow-[0_24px_80px_rgba(0,0,0,0.6)] animate-slide-up">
            <h3 className="text-xl font-semibold text-graphite-100">Настройка Telegram bot</h3>
            <p className={`mt-1 text-sm font-medium ${telegramStatus === "Активен" ? "text-emerald-400" : telegramStatus === "Не настроен" ? "text-graphite-400" : "text-amber-400"}`}><span className="mr-2">●</span>{telegramStatus === "Проверьте данные" ? <span className="inline-block align-top text-xs leading-5">Проверьте токен и доступ к Telegram API с Вашего сервера</span> : telegramStatus}</p>
             <p className={`mt-2 text-sm font-medium ${telegramReachable === null ? "text-graphite-400" : telegramReachable ? "text-emerald-400" : "text-red-400"}`} role="status">Состояние: {telegramReachable === null ? "Проверка..." : telegramReachable ? "Стабильно" : "Нет доступа"}</p>
             {telegramRetrySeconds !== null ? (
               <div className="mb-6 mt-3 flex items-center justify-between rounded-xl border border-red-500/20 bg-gradient-to-r from-red-500/10 to-graphite-800/60 px-4 py-3 shadow-inner" role="timer" aria-live="off">
                 <div className="flex items-center gap-2.5"><span className="h-2 w-2 rounded-full bg-red-400 shadow-[0_0_10px_rgba(248,113,113,0.6)]" /><span className="text-sm text-graphite-300">Повтор через...</span></div>
                 <span className="rounded-lg border border-red-500/20 bg-red-500/10 px-2.5 py-1 font-mono text-sm font-semibold tabular-nums text-red-300">{telegramRetrySeconds} с</span>
               </div>
             ) : (
               <div className="mb-6 mt-3 rounded-xl border border-graphite-700/70 bg-gradient-to-br from-graphite-800/80 to-graphite-900 p-3 shadow-inner" aria-label="Три проверки соединения с Telegram">
                 <div className="mb-2.5 flex items-center justify-between text-[10px] font-medium uppercase tracking-widest text-graphite-500"><span>Проверка Telegram API</span><span className="font-mono tabular-nums">{telegramChecks.filter(check => check === "success" || check === "failed").length} / 3</span></div>
                 <div className="flex gap-2">{telegramChecks.map((check, index) => (
                   <div key={index} className={`flex h-9 min-w-0 flex-1 items-center gap-2 rounded-lg border px-2.5 transition-all duration-300 ${check === "success" ? "border-emerald-500/30 bg-emerald-500/10 shadow-[0_0_14px_rgba(52,211,153,0.1)]" : check === "failed" ? "border-red-500/25 bg-red-500/10" : check === "checking" ? "border-accent-500/40 bg-accent-500/10 shadow-[0_0_14px_rgba(59,130,246,0.15)]" : "border-graphite-700 bg-graphite-800/70"}`} title={`Проверка ${index + 1}: ${check === "success" ? "успешно" : check === "failed" ? "нет доступа" : check === "checking" ? "выполняется" : "ожидание"}`}>
                     <span className={`font-mono text-xs font-semibold tabular-nums ${check === "success" ? "text-emerald-400" : check === "failed" ? "text-red-400" : check === "checking" ? "text-accent-400" : "text-graphite-500"}`}>0{index + 1}</span>
                     <span className={`h-1.5 min-w-0 flex-1 rounded-full transition-all duration-300 ${check === "success" ? "bg-emerald-400 shadow-[0_0_8px_rgba(52,211,153,0.6)]" : check === "failed" ? "bg-red-400/80" : check === "checking" ? "animate-pulse bg-accent-400" : "bg-graphite-600/60"}`} />
                   </div>
                 ))}</div>
               </div>
             )}
            {([["Token бота", telegramToken, setTelegramToken, "Токен от BotFather", "token"], ["ID чата / канала", telegramChat, setTelegramChat, "Числовой ID чата или канала", "chat"]] as const).map(([label, value, setter, hint, field]) => (
              <label key={field} className="mb-4 block text-sm text-graphite-300">{label}
                <div className="relative mt-2">
                  <input type="text" name={field === "token" ? "telegram-bot-token" : "telegram-chat-id"} value={value} onChange={e => { if (field === "token") telegramTokenEditedRef.current = true; else telegramChatEditedRef.current = true; setter(e.target.value); setTelegramFeedback(""); }} onFocus={() => setTelegramFocus(field)} onBlur={() => setTelegramFocus("")} placeholder={telegramFocus === field ? "" : hint} autoComplete="off" spellCheck={false} className="w-full rounded-xl border border-graphite-700 bg-graphite-800 px-4 py-3 pr-12 text-graphite-100 placeholder:text-graphite-500 focus:outline-none focus:ring-2 focus:ring-accent-500/40" />
                  {value && <button type="button" onClick={() => { if (field === "token") telegramTokenEditedRef.current = true; else telegramChatEditedRef.current = true; setter(""); setTelegramFeedback(""); }} aria-label={`Очистить ${label}`} className="absolute right-3 top-1/2 -translate-y-1/2 rounded-lg px-2 py-1 text-graphite-400 hover:bg-graphite-700 hover:text-white">×</button>}
                </div>
              </label>
            ))}
            {telegramFeedback && <p role="status" className={`mb-4 rounded-xl border px-4 py-3 text-sm ${telegramFeedback === "Настройки бота сохранены" ? "border-emerald-500/30 bg-emerald-500/10 text-emerald-400" : "border-amber-500/30 bg-amber-500/10 text-amber-400"}`}>{telegramFeedback}</p>}
            <button type="button" onClick={saveTelegram} disabled={telegramSaving} className="w-full rounded-xl bg-gradient-to-r from-accent-500 to-accent-600 py-3 font-semibold text-white shadow-lg shadow-accent-500/20 transition-all hover:brightness-110 disabled:opacity-50">{telegramSaving ? "Проверка и сохранение..." : "Сохранить"}</button>
            <button type="button" onClick={() => setTelegramOpen(false)} className="mt-3 w-full rounded-xl border border-graphite-700 bg-graphite-800 py-3 font-medium text-graphite-300 transition-colors hover:text-white">Закрыть</button>
          </div>
        </div>
      )}

      {extendModal && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 backdrop-blur-sm p-4">
          <div className="bg-graphite-900 border border-graphite-800 rounded-2xl p-6 w-full max-w-sm animate-slide-up shadow-2xl">
            <h3 className="text-lg font-semibold text-graphite-100 mb-2">Продлить подписку</h3>
            <p className="text-graphite-400 text-sm mb-4">{extendModal.name}</p>
            <div className="flex gap-2 mb-4">{(["months", "days", "hours"] as const).map((t) => <button key={t} onClick={() => setExtendType(t)} className={`px-3 py-1.5 rounded-lg text-xs font-medium transition-all ${extendType === t ? "bg-accent-500 text-white" : "bg-graphite-800 text-graphite-400 border border-graphite-700"}`}>{t === "months" && "Месяцы"}{t === "days" && "Дни"}{t === "hours" && "Часы"}</button>)}</div>
            <div className="mb-4">
              {extendType === "months" && <div className="flex items-center gap-2"><input type="number" min={1} value={extendMonths} onChange={(e) => setExtendMonths(Number(e.target.value) || 1)} onFocus={(e) => e.target.select()} className="w-24 bg-graphite-800 border border-graphite-700 rounded-xl px-4 py-3 text-graphite-100 text-center focus:outline-none focus:ring-2 focus:ring-accent-500/50" /><span className="text-graphite-400 text-sm">месяц(ев)</span></div>}
              {extendType === "days" && <div className="flex items-center gap-2"><input type="number" min={1} value={extendDays} onChange={(e) => setExtendDays(Number(e.target.value) || 1)} onFocus={(e) => e.target.select()} className="w-24 bg-graphite-800 border border-graphite-700 rounded-xl px-4 py-3 text-graphite-100 text-center focus:outline-none focus:ring-2 focus:ring-accent-500/50" /><span className="text-graphite-400 text-sm">дней</span></div>}
              {extendType === "hours" && <div className="flex items-center gap-2"><input type="number" min={0} value={extendHours} onChange={(e) => setExtendHours(Number(e.target.value) || 0)} onFocus={(e) => e.target.select()} className="w-20 bg-graphite-800 border border-graphite-700 rounded-xl px-3 py-3 text-graphite-100 text-center focus:outline-none focus:ring-2 focus:ring-accent-500/50" /><span className="text-graphite-400 text-sm">ч.</span><input type="number" min={0} max={59} value={extendMinutes} onChange={(e) => setExtendMinutes(Number(e.target.value) || 0)} onFocus={(e) => e.target.select()} className="w-20 bg-graphite-800 border border-graphite-700 rounded-xl px-3 py-3 text-graphite-100 text-center focus:outline-none focus:ring-2 focus:ring-accent-500/50" /><span className="text-graphite-400 text-sm">мин.</span></div>}
            </div>
            <div className="flex gap-3"><button onClick={() => setExtendModal(null)} className="flex-1 py-3 rounded-xl bg-graphite-800 border border-graphite-700 text-graphite-300 hover:text-graphite-100 transition-all font-medium">Отмена</button><button onClick={extendSubscription} className="flex-1 py-3 rounded-xl bg-accent-500 hover:bg-accent-600 text-white font-medium transition-all">Продлить</button></div>
          </div>
        </div>
      )}

      <footer className="shrink-0 w-full border-t border-graphite-800/50 bg-graphite-950 px-4 sm:px-6 lg:px-8 py-3 text-center">
        <p className="text-graphite-600 text-xs">{initialCfg.footerText || "SubManager by LarsGravesen"}</p>
      </footer>

      {/* Pause notification */}
      {pauseMsg && (
        <div className="fixed bottom-6 left-1/2 -translate-x-1/2 z-50 bg-yellow-500/20 border border-yellow-500/30 text-yellow-300 text-sm rounded-xl px-6 py-3 animate-fade-in shadow-lg backdrop-blur-sm">
          {pauseMsg}
        </div>
      )}

      {/* Pause Modal */}
      {pauseModal && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 backdrop-blur-sm p-4">
          <div className="bg-graphite-900 border border-graphite-800 rounded-2xl p-6 w-full max-w-md animate-slide-up shadow-2xl">
            <h3 className="text-lg font-semibold text-graphite-100 mb-1">Приостановить подписку</h3>
            <p className="text-graphite-400 text-sm mb-4">{pauseModal.name}</p>

            <div className="mb-3">
              <label className="block text-sm text-graphite-400 mb-1.5">Причина для клиента</label>
              <input ref={(el) => { pauseInputRef.current = el; }} value={pauseReason} onChange={(e) => setPauseReason(e.target.value)} className="w-full bg-graphite-800 border border-graphite-700 rounded-xl px-4 py-3 text-graphite-100 placeholder-graphite-500 focus:outline-none focus:ring-2 focus:ring-accent-500/50 transition-all" placeholder="Подписка приостановлена" />
            </div>

            <div className="flex gap-2 mb-4">
              {["🛑", "🚫", "⏳", "❌", "⚠️"].map((e) => (
                <button key={e} type="button" onClick={() => insertEmoji(e)} className="w-9 h-9 flex items-center justify-center bg-graphite-800 hover:bg-graphite-700 border border-graphite-700 rounded-lg text-lg transition-colors">{e}</button>
              ))}
            </div>

            <label className="flex items-center justify-between py-2 cursor-pointer mb-2">
              <span className="text-sm text-graphite-300">Добавить резервные ключи</span>
              <button type="button" onClick={() => setPauseWithBackup(!pauseWithBackup)} className={`w-10 h-6 rounded-full transition-colors flex items-center px-0.5 ${pauseWithBackup ? "bg-accent-500" : "bg-graphite-700"}`}>
                <div className={`w-5 h-5 rounded-full bg-white transition-transform ${pauseWithBackup ? "translate-x-4" : ""}`} />
              </button>
            </label>

            {pauseWithBackup && (
              <div className="mb-4">
                <label className="block text-xs text-graphite-500 mb-1">Ключи через запятую (vless://, vmess:// и т.д.)</label>
                <textarea value={pauseBackupKeys} onChange={(e) => setPauseBackupKeys(e.target.value)} rows={3} className="w-full bg-graphite-800 border border-graphite-700 rounded-xl px-4 py-3 text-sm text-graphite-100 placeholder-graphite-600 focus:outline-none focus:ring-1 focus:ring-accent-500/50 font-mono resize-none" placeholder="vless://..., vmess://..." />
                <p className="text-xs text-graphite-600 mt-1">Имена: ⚠️Резервный 1, ⚠️Резервный 2...</p>
              </div>
            )}

            <div className="flex gap-3">
              <button onClick={() => setPauseModal(null)} className="flex-1 py-3 rounded-xl bg-graphite-800 border border-graphite-700 text-graphite-300 hover:text-graphite-100 transition-all font-medium">Отменить</button>
              <button onClick={confirmPause} className="flex-1 py-3 rounded-xl bg-yellow-500 hover:bg-yellow-600 text-graphite-950 font-medium transition-all">Приостановить</button>
            </div>
          </div>
        </div>
      )}

      {reportSub && <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/70 p-4 backdrop-blur-sm"><div className="flex max-h-[85dvh] w-full max-w-xl flex-col rounded-2xl border border-graphite-700 bg-graphite-900 p-6 shadow-2xl"><div className="mb-4 flex items-start justify-between gap-4"><div><h3 className="text-lg font-semibold text-graphite-100">Сообщения о проблемах</h3><p className="text-sm text-graphite-400">{reportSub.name}</p></div><button onClick={() => setReportSub(null)} className="text-graphite-400 hover:text-white">Закрыть</button></div>{reportsLoading ? <div className="my-10 self-center h-7 w-7 animate-spin rounded-full border-2 border-accent-500 border-t-transparent" /> : reportsError ? <p className="rounded-xl bg-red-500/10 p-4 text-sm text-red-400">{reportsError}</p> : reports.length === 0 ? <p className="py-10 text-center text-sm text-graphite-500">Сообщений нет</p> : <><div className="mb-3 flex items-center justify-between"><p className="text-xs text-graphite-500">{newOnly ? "Новые сообщения" : `Всего сообщений: ${reports.length}`}</p>{newOnly && <button onClick={() => setNewOnly(false)} className="text-xs text-accent-400 hover:text-accent-300">Показать всю историю</button>}</div><div className="min-h-0 space-y-3 overflow-y-auto">{(newOnly ? reports.filter(report => report.isRead === false).slice(0, 1).length ? reports.filter(report => report.isRead === false).slice(0, 1) : reports.slice(0, 1) : reports).map(report => <article key={report.id} className={`rounded-xl border p-4 ${report.type === "renewal" ? "border-red-500/30 bg-red-500/10" : "border-yellow-500/20 bg-graphite-800/70"}`}><div className="mb-2 flex items-center justify-between gap-3 text-xs text-graphite-500"><span>{new Date(report.createdAt).toLocaleString("ru-RU")} · IP: {report.ip || "unknown"}</span><button onClick={() => setDeleteReport(report)} className="text-red-400 hover:text-red-300">Удалить</button></div><p className={`mb-2 text-xs font-medium ${report.type === "renewal" ? "text-red-400" : "text-yellow-400"}`}>{report.type === "renewal" ? "Запрос на продление" : "Сообщение о проблеме"}</p><p className="whitespace-pre-wrap break-words text-sm leading-relaxed text-graphite-200">{report.message}</p></article>)}</div></>}</div></div>}

      {deleteReport && <div className="fixed inset-0 z-[60] flex items-center justify-center bg-black/75 p-4"><div className="w-full max-w-sm rounded-2xl border border-graphite-700 bg-graphite-900 p-6 shadow-2xl"><h3 className="text-lg font-semibold text-graphite-100">Удалить сообщение?</h3><p className="mt-2 text-sm text-graphite-400">Это действие нельзя отменить.</p><div className="mt-5 flex gap-3"><button onClick={() => setDeleteReport(null)} className="flex-1 rounded-xl border border-graphite-700 bg-graphite-800 py-3 text-graphite-300">Отмена</button><button onClick={confirmDeleteReport} className="flex-1 rounded-xl bg-red-500 py-3 font-medium text-white hover:bg-red-600">Удалить</button></div></div></div>}

      {/* Restart Modal */}
      {showRestart && (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 backdrop-blur-sm p-4">
          <div className="bg-graphite-900 border border-graphite-800 rounded-2xl p-6 w-full max-w-sm animate-slide-up shadow-2xl">
            <div className="flex justify-center mb-4">
              <div className="w-14 h-14 rounded-full bg-red-500/10 border border-red-500/20 flex items-center justify-center">
                <svg className="w-7 h-7 text-red-400" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}><path strokeLinecap="round" strokeLinejoin="round" d="M12 9v2m0 4h.01m-6.938 4h13.856c1.54 0 2.502-1.667 1.732-3L13.732 4c-.77-1.333-2.694-1.333-3.464 0L3.34 16c-.77 1.333.192 3 1.732 3z" /></svg>
              </div>
            </div>
            <h3 className="text-lg font-semibold text-graphite-100 text-center mb-2">Перезапуск сервиса</h3>
            <p className="text-graphite-400 text-sm text-center mb-5">Сервис будет недоступен несколько секунд. Продолжить?</p>
            <div className="flex gap-3">
              <button onClick={() => setShowRestart(false)} className="flex-1 py-3 rounded-xl bg-graphite-800 border border-graphite-700 text-graphite-300 hover:text-graphite-100 transition-all font-medium">Отмена</button>
              <button onClick={async () => { setRestarting(true); await adminFetch("/api/system/restart", { method: "POST" }); setTimeout(() => window.location.reload(), 5000); }} disabled={restarting} className="flex-1 py-3 rounded-xl bg-red-500 hover:bg-red-600 text-white font-medium transition-all disabled:opacity-50">
                {restarting ? "Перезапуск..." : "Перезапустить"}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
