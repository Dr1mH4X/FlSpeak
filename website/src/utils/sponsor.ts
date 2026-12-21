import { CLOUD_API_BASE } from '../config/cloudHost.ts';

export type ClaimStatus = 'active' | 'expired' | 'blocked';

export interface ClaimSuccess {
  cdk: string;
  status: ClaimStatus;
  expires_at: number;
  period_resets_at: number;
  monthly_quota_bytes: number;
  used_bytes: number;
}

export type ClaimErrorCode =
  | 'empty_order'
  | 'invalid_order'
  | 'cdk_blocked'
  | 'not_found'
  | 'rate_limited'
  | 'server_error'
  | 'network_error';

export type OrderValidationResult =
  | { ok: true; value: string }
  | { ok: false; error: 'empty_order' | 'invalid_order' };

export type ClaimOrderResult =
  | { ok: true; data: ClaimSuccess }
  | { ok: false; error: ClaimErrorCode; message?: string };

const ORDER_NO_PATTERN = /^[A-Za-z0-9_-]{6,64}$/;
const KIB = 1024;
const MIB = 1024 * 1024;
const GIB = 1024 * 1024 * 1024;

export function normalizeOrderNo(raw: string): string {
  return raw.replace(/[\s\u200B-\u200D\uFEFF]+/g, '').trim();
}

export function validateOrderNo(raw: string): OrderValidationResult {
  const normalized = normalizeOrderNo(raw);
  if (normalized.length === 0) {
    return { ok: false, error: 'empty_order' };
  }
  if (!ORDER_NO_PATTERN.test(normalized)) {
    return { ok: false, error: 'invalid_order' };
  }
  return { ok: true, value: normalized };
}

export function formatQuotaBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 MiB';
  }
  if (bytes < MIB) {
    return `${Math.max(1, Math.round(bytes / KIB))} KiB`;
  }
  if (bytes < GIB) {
    return `${(bytes / MIB).toFixed(1)} MiB`;
  }
  return `${(bytes / GIB).toFixed(2)} GiB`;
}

export function getQuotaSummary(monthlyQuotaBytes: number, usedBytes: number) {
  const total = Number.isFinite(monthlyQuotaBytes)
    ? Math.max(0, monthlyQuotaBytes)
    : 0;
  const used = Number.isFinite(usedBytes) ? Math.max(0, usedBytes) : 0;
  const remaining = Math.max(0, total - used);
  const usedRatio = total > 0 ? Math.min(1, used / total) : 0;
  return {
    totalBytes: total,
    usedBytes: used,
    remainingBytes: remaining,
    usedRatio,
    totalLabel: formatQuotaBytes(total),
    usedLabel: formatQuotaBytes(used),
    remainingLabel: formatQuotaBytes(remaining),
  };
}

export function epochSecondsToIso(
  value: number | string | null | undefined
): string | null {
  if (value === null || value === undefined) return null;
  if (typeof value === 'string') {
    const trimmed = value.trim();
    if (!trimmed) return null;
    if (/^\d+$/.test(trimmed)) {
      return epochSecondsToIso(Number(trimmed));
    }
    const parsed = new Date(trimmed);
    return Number.isNaN(parsed.getTime()) ? null : parsed.toISOString();
  }
  if (!Number.isFinite(value) || value <= 0) return null;
  const ms = value > 1e12 ? value : value * 1000;
  const parsed = new Date(ms);
  return Number.isNaN(parsed.getTime()) ? null : parsed.toISOString();
}

export function formatExpiryDisplay(
  value: number | string | null | undefined,
  formatDate: (iso: string | null | undefined) => string
): string {
  const iso = epochSecondsToIso(value);
  if (!iso) return '—';
  const formatted = formatDate(iso);
  return formatted || iso.slice(0, 10);
}

export function mapClaimHttpError(
  status: number,
  bodyCode?: string | null
): ClaimErrorCode {
  const code = (bodyCode ?? '').toUpperCase();
  if (code === 'CDK_BLOCKED') return 'cdk_blocked';
  if (code === 'ORDER_NOT_FOUND') return 'not_found';
  if (
    code === 'ORDER_INVALID' ||
    code === 'INVALID_ORDER' ||
    code === 'BAD_REQUEST'
  ) {
    return 'invalid_order';
  }
  if (code === 'RATE_LIMITED') return 'rate_limited';
  if (status === 400) return 'invalid_order';
  if (status === 403) return 'cdk_blocked';
  if (status === 404) return 'not_found';
  if (status === 429) return 'rate_limited';
  if (status >= 500) return 'server_error';
  return 'not_found';
}

function isValidClaimStatus(value: unknown): value is ClaimStatus {
  return value === 'active' || value === 'expired' || value === 'blocked';
}

function parseClaimSuccess(payload: unknown): ClaimSuccess | null {
  if (!payload || typeof payload !== 'object') return null;
  const record = payload as Record<string, unknown>;
  if (typeof record.cdk !== 'string' || record.cdk.trim().length === 0) {
    return null;
  }
  if (!isValidClaimStatus(record.status)) return null;
  const expiresAt = Number(record.expires_at);
  const periodResetsAt = Number(record.period_resets_at);
  const monthlyQuotaBytes = Number(record.monthly_quota_bytes);
  const usedBytes = Number(record.used_bytes);
  if (
    !Number.isFinite(expiresAt) ||
    !Number.isFinite(periodResetsAt) ||
    !Number.isFinite(monthlyQuotaBytes) ||
    !Number.isFinite(usedBytes)
  ) {
    return null;
  }
  return {
    cdk: record.cdk.trim(),
    status: record.status,
    expires_at: expiresAt,
    period_resets_at: periodResetsAt,
    monthly_quota_bytes: monthlyQuotaBytes,
    used_bytes: usedBytes,
  };
}

export async function claimOrderCode(
  rawOrderNo: string,
  options?: {
    apiBase?: string;
    fetchImpl?: typeof fetch;
    signal?: AbortSignal;
  }
): Promise<ClaimOrderResult> {
  const validation = validateOrderNo(rawOrderNo);
  if (!validation.ok) {
    return { ok: false, error: validation.error };
  }

  const base = (options?.apiBase ?? CLOUD_API_BASE).replace(/\/+$/, '');
  const fetchFn = options?.fetchImpl ?? fetch;

  let response: Response;
  try {
    response = await fetchFn(`${base}/v1/orders/claim`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ out_trade_no: validation.value }),
      signal: options?.signal,
    });
  } catch {
    return { ok: false, error: 'network_error' };
  }

  let body: unknown = null;
  try {
    body = await response.json();
  } catch {
    body = null;
  }

  if (!response.ok) {
    const errRecord =
      body && typeof body === 'object'
        ? (body as Record<string, unknown>)
        : null;
    const bodyCode =
      typeof errRecord?.code === 'string' ? errRecord.code : null;
    const message =
      typeof errRecord?.message === 'string' ? errRecord.message : undefined;
    return {
      ok: false,
      error: mapClaimHttpError(response.status, bodyCode),
      message,
    };
  }

  const data = parseClaimSuccess(body);
  if (!data) {
    return { ok: false, error: 'server_error' };
  }
  return { ok: true, data };
}
