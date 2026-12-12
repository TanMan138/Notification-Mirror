import { getPreferenceValues } from "@raycast/api";

export const PAGE_SIZE = 50;
export const MAX_ROWS = 500;

const LIST_COLUMNS =
  "id,notification_key,app_name,title,body_text,is_dismissed,is_repliable,reply_status,reply_text,created_at";

export type ReplyStatus = "pending" | "sent" | "failed";

export interface Row {
  // bigint on projects from the documented SQL, uuid on older ones.
  id: string | number;
  notification_key: string;
  app_name: string | null;
  title: string;
  body_text: string | null;
  is_dismissed: boolean;
  is_repliable: boolean | null;
  reply_status: string | null;
  reply_text: string | null;
  created_at: string;
}

/** Which rows the dropdown selects. `apps` holds every raw app_name behind one display name. */
export type RowFilter =
  { kind: "all" } | { kind: "active" } | { kind: "app"; displayName: string; rawNames: (string | null)[] };

export class HttpError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
    this.name = "HttpError";
  }
}

// Same rule as the Mac app's Config.swift: host-only values get https://.
export function baseURL(raw: string): string {
  const trimmed = raw.trim().replace(/\/+$/, "");
  return /^https?:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`;
}

/** Returns a reason the URL preference cannot work, or undefined when it looks usable. */
export function urlProblem(raw: string): string | undefined {
  if (!raw.trim()) return "The Supabase Project URL preference is empty.";
  let parsed: URL;
  try {
    parsed = new URL(baseURL(raw));
  } catch {
    return "The Supabase Project URL preference is not a valid URL.";
  }
  if (!parsed.hostname.includes(".")) return `"${parsed.hostname}" is not a full host name.`;
  if (parsed.pathname !== "/" && parsed.pathname !== "")
    return "Use the project URL only, without a path such as /rest/v1.";
  return undefined;
}

export function connection() {
  const { supabaseUrl, supabaseKey } = getPreferenceValues<Preferences>();
  const key = supabaseKey.trim();
  return {
    base: baseURL(supabaseUrl),
    headers: { apikey: key, Authorization: `Bearer ${key}` } as Record<string, string>,
  };
}

/** Same rule as the Mac app: trimmed, non-breaking spaces count as spaces, empty is "Unknown". */
export function displayAppName(raw: string | null): string {
  // Spaces only, as in the SQL mirror_app_key: trim() would also strip tabs and
  // write a key the database triggers do not match.
  return (raw ?? "").replace(/\u00a0/g, " ").replace(/^ +| +$/g, "") || "Unknown";
}

/**
 * Turns what the user typed into a LIKE pattern that matches it literally.
 * `%`, `_` and `\` are escaped; `*` is dropped because PostgREST always reads
 * it as a wildcard and offers no way to escape it.
 */
export function likePattern(text: string): string {
  const literal = text.replace(/\*/g, "").trim();
  if (!literal) return "";
  return `*${literal.replace(/[\\%_]/g, "\\$&")}*`;
}

// Inside a logic tree, a double-quoted value may contain reserved characters.
function quoted(value: string): string {
  return `"${value.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
}

function appCondition(rawNames: (string | null)[]): string | undefined {
  const parts = rawNames.map((raw) => (raw === null ? "app_name.is.null" : `app_name.eq.${quoted(raw)}`));
  if (parts.length === 0) return undefined;
  return parts.length === 1 ? parts[0] : `or(${parts.join(",")})`;
}

/**
 * Builds the list request for one page. Every condition goes into a single
 * `and=(...)` logic tree, so the keyset cursor, search and dropdown filter
 * combine without repeating a query key.
 */
export function listURL(base: string, filter: RowFilter, search: string, lastItem?: Row): string {
  const conditions: string[] = [];
  if (lastItem) {
    const ts = lastItem.created_at;
    const id = String(lastItem.id);
    conditions.push(`or(created_at.lt.${ts},and(created_at.eq.${ts},id.lt.${id}))`);
  }
  if (filter.kind === "active") conditions.push("is_dismissed.eq.false");
  if (filter.kind === "app") {
    const condition = appCondition(filter.rawNames);
    if (condition) conditions.push(condition);
  }
  const pattern = likePattern(search);
  if (pattern) {
    const value = quoted(pattern);
    // app_name is searched too, so an app missing from the dropdown can still be found.
    conditions.push(`or(title.ilike.${value},body_text.ilike.${value},app_name.ilike.${value})`);
  }

  const params = new URLSearchParams({
    select: LIST_COLUMNS,
    order: "created_at.desc,id.desc",
    limit: String(PAGE_SIZE),
  });
  if (conditions.length > 0) params.set("and", `(${conditions.join(",")})`);
  // URLSearchParams turns "+" (as in +00:00) into %2B, and spaces into "+".
  return `${base}/rest/v1/notifications?${params.toString()}`;
}

export function appNamesURL(base: string): string {
  const params = new URLSearchParams({ select: "app_name", order: "created_at.desc", limit: "1000" });
  return `${base}/rest/v1/notifications?${params.toString()}`;
}

export async function parseJSON<T>(response: Response): Promise<T> {
  if (!response.ok) {
    let detail = response.statusText;
    try {
      const body = (await response.json()) as { message?: string };
      if (body?.message) detail = body.message;
    } catch {
      // Body was not JSON; keep the status text.
    }
    throw new HttpError(response.status, `HTTP ${response.status}${detail ? `: ${detail}` : ""}`);
  }
  return (await response.json()) as T;
}

export type ErrorKind = "auth" | "offline" | "other";

const OFFLINE_CODES = new Set([
  "ENOTFOUND",
  "EAI_AGAIN",
  "ECONNREFUSED",
  "ECONNRESET",
  "ENETUNREACH",
  "EHOSTUNREACH",
  "ETIMEDOUT",
  "UND_ERR_CONNECT_TIMEOUT",
  "UND_ERR_SOCKET",
]);

export function classifyError(error: Error): ErrorKind {
  if (error instanceof HttpError) return error.status === 401 || error.status === 403 ? "auth" : "other";
  const cause = (error as Error & { cause?: { code?: string } }).cause;
  if (cause?.code && OFFLINE_CODES.has(cause.code)) return "offline";
  if (error.name === "TypeError" && /fetch failed/i.test(error.message)) return "offline";
  return "other";
}

function rowURL(base: string, id: string | number, select?: string): string {
  const params = new URLSearchParams();
  if (select) params.set("select", select);
  params.set("id", `eq.${String(id)}`);
  return `${base}/rest/v1/notifications?${params.toString()}`;
}

/**
 * Updates one row by primary key. Never by notification_key: messaging apps
 * reuse one key for a whole conversation, so the key would hit every message.
 */
export async function patchRow(id: string | number, body: Record<string, unknown>): Promise<void> {
  const { base, headers } = connection();
  const response = await fetch(rowURL(base, id), {
    method: "PATCH",
    headers: { ...headers, "Content-Type": "application/json", Prefer: "return=minimal" },
    body: JSON.stringify(body),
  });
  if (!response.ok) await parseJSON(response);
}

export async function muteApp(rawAppName: string | null): Promise<void> {
  const { base, headers } = connection();
  const response = await fetch(`${base}/rest/v1/muted_apps?on_conflict=app_name`, {
    method: "POST",
    headers: { ...headers, "Content-Type": "application/json", Prefer: "resolution=ignore-duplicates,return=minimal" },
    body: JSON.stringify({ app_name: displayAppName(rawAppName) }),
  });
  if (!response.ok) await parseJSON(response);
}

export async function fetchReplyStatus(id: string | number, signal?: AbortSignal): Promise<string | null> {
  const { base, headers } = connection();
  const response = await fetch(rowURL(base, id, "reply_status"), { headers, signal });
  const rows = await parseJSON<{ reply_status: string | null }[]>(response);
  return rows[0]?.reply_status ?? null;
}

/** Fetches the newest stored icon for one raw app_name; null app_name means "is null". */
export async function fetchIconBase64(rawAppName: string | null): Promise<string | undefined> {
  const { base, headers } = connection();
  const params = new URLSearchParams({ select: "base64_icon" });
  // Quoted inside a logic tree, like the list filter, so names with quotes or commas match exactly.
  params.set("and", `(${appCondition([rawAppName])},base64_icon.not.is.null)`);
  params.set("order", "created_at.desc");
  params.set("limit", "1");
  const response = await fetch(`${base}/rest/v1/notifications?${params.toString()}`, { headers });
  const rows = await parseJSON<{ base64_icon: string | null }[]>(response);
  return rows[0]?.base64_icon ?? undefined;
}
