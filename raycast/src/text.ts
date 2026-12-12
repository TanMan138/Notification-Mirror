export function relativeTime(iso: string): string {
  const seconds = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 1000));
  if (seconds < 60) return "just now";
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return `${Math.floor(hours / 24)} d ago`;
}

export function absoluteTime(iso: string): string {
  const date = new Date(iso);
  return Number.isNaN(date.getTime()) ? iso : date.toLocaleString();
}

const CODE_WORDS =
  /\b(code|otp|verification|verify|passcode|password|pin|2fa|one[-\s]?time|security|login|sign[-\s]?in)\b/i;
// 4-8 digits standing alone: not part of a longer number, a decimal, a time, a date or an amount.
const STANDALONE_CODE = /(?<![\d$£€₹#.,:/+-])\d{4,8}(?!\d|[.,:]\d|%|\/)/g;
const BARE_CODE = /^\s*(\d{4,8})\s*$/;

/** A one-time code in the notification, if it looks like it carries one. */
export function detectCode(title: string, body: string | null): string | undefined {
  const text = `${title}\n${body ?? ""}`;
  const bare = (body ?? "").match(BARE_CODE) ?? title.match(BARE_CODE);
  if (bare) return bare[1];
  if (!CODE_WORDS.test(text)) return undefined;
  return text.match(STANDALONE_CODE)?.[0];
}

/** The first https link in the notification. */
export function detectURL(title: string, body: string | null): string | undefined {
  const match = `${title}\n${body ?? ""}`.match(/https:\/\/[^\s<>"'`]+/i);
  if (!match) return undefined;
  let url = match[0].replace(/[.,;:!?]+$/, "");
  // Drop a closing bracket that belongs to the surrounding sentence.
  while (/[)\]}]$/.test(url)) {
    const close = url.slice(-1);
    const open = close === ")" ? "(" : close === "]" ? "[" : "{";
    if (url.split(open).length >= url.split(close).length) break;
    url = url.slice(0, -1);
  }
  try {
    return new URL(url).toString();
  } catch {
    return undefined;
  }
}

/** Shows notification text literally in Raycast markdown, keeping its line breaks. */
export function markdownText(text: string): string {
  return text
    .replace(/([\\`*_{}[\]()#+\-.!|<>~])/g, "\\$1")
    .split(/\r?\n/)
    .join("  \n");
}
