export class RequestTimeoutError extends Error {
  constructor(timeoutMs: number) {
    super(`Request timed out after ${timeoutMs} ms`);
    this.name = "RequestTimeoutError";
  }
}

export function adminApiUrl(path: string): string {
  if (!path.startsWith("/api/") || typeof window === "undefined") return path;
  const adminPath = window.location.pathname.split("/").filter(Boolean)[0];
  return adminPath ? `/${adminPath}${path}` : path;
}

export function adminFetch(input: string, init?: RequestInit): Promise<Response> {
  return fetch(adminApiUrl(input), init);
}

export async function fetchWithTimeout(
  input: RequestInfo | URL,
  init: RequestInit = {},
  timeoutMs = 10_000
): Promise<Response> {
  const controller = new AbortController();
  const { signal: externalSignal, ...requestInit } = init;
  const abortForExternalSignal = () => controller.abort(externalSignal?.reason);

  if (externalSignal?.aborted) {
    abortForExternalSignal();
  } else {
    externalSignal?.addEventListener("abort", abortForExternalSignal, { once: true });
  }

  const timeout = window.setTimeout(() => controller.abort(), timeoutMs);
  const target = typeof input === "string" ? adminApiUrl(input) : input;
  try {
    return await fetch(target, { ...requestInit, signal: controller.signal });
  } catch (error) {
    if (controller.signal.aborted && !externalSignal?.aborted) {
      throw new RequestTimeoutError(timeoutMs);
    }
    throw error;
  } finally {
    window.clearTimeout(timeout);
    externalSignal?.removeEventListener("abort", abortForExternalSignal);
  }
}
