import { environment } from "@raycast/api";
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { promisify } from "node:util";
import { useEffect, useState } from "react";
import { connection, fetchIconBase64 } from "./api";

const execFileAsync = promisify(execFile);

const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000;
const FAILURE_BACKOFF_MS = 10 * 60 * 1000;

const inFlight = new Map<string, Promise<string | undefined>>();
const failedAt = new Map<string, number>();
const resolved = new Map<string, string>();

function iconDir(): string {
  return join(environment.supportPath, "icons");
}

// A null app_name and the literal string "null" must not share a file, and a
// different Supabase project must not reuse another project's icons.
function cacheKey(rawAppName: string | null): string {
  const project = connection().base;
  return rawAppName === null ? `${project}\u0000null` : `${project}\u0000s:${rawAppName}`;
}

function iconFile(key: string): string {
  return join(iconDir(), `${createHash("sha256").update(key).digest("hex")}.png`);
}

async function freshness(path: string): Promise<"fresh" | "stale" | "missing"> {
  try {
    const info = await stat(path);
    return Date.now() - info.mtimeMs < MAX_AGE_MS ? "fresh" : "stale";
  } catch {
    return "missing";
  }
}

// The phone sends lossy WebP, which Raycast cannot be trusted to draw, so sips re-encodes it as PNG.
async function download(rawAppName: string | null, finalPath: string): Promise<boolean> {
  const base64 = await fetchIconBase64(rawAppName);
  if (!base64) return false;
  const bytes = Buffer.from(base64, "base64");
  if (bytes.length === 0) return false;

  await mkdir(iconDir(), { recursive: true });
  const stem = `${finalPath}.${process.pid}.${Date.now()}.${Math.random().toString(36).slice(2)}`;
  const tmpWebp = `${stem}.webp`;
  const tmpPng = `${stem}.tmp.png`;
  try {
    await writeFile(tmpWebp, bytes);
    await execFileAsync("/usr/bin/sips", ["-s", "format", "png", tmpWebp, "--out", tmpPng]);
    await rename(tmpPng, finalPath);
    return true;
  } finally {
    await rm(tmpWebp, { force: true });
    await rm(tmpPng, { force: true });
  }
}

async function load(rawAppName: string | null, key: string): Promise<string | undefined> {
  const path = iconFile(key);
  const state = await freshness(path);
  if (state === "fresh") return path;

  const lastFailure = failedAt.get(key);
  if (lastFailure !== undefined && Date.now() - lastFailure < FAILURE_BACKOFF_MS) {
    return state === "stale" ? path : undefined;
  }
  try {
    if (await download(rawAppName, path)) return path;
  } catch {
    // Network, HTTP or sips failure: fall through to the back-off below.
  }
  failedAt.set(key, Date.now());
  return state === "stale" ? path : undefined;
}

/** Resolves to a cached PNG for the app, or undefined when none can be made. Never throws. */
export function getAppIconPath(rawAppName: string | null): Promise<string | undefined> {
  const key = cacheKey(rawAppName);
  const known = resolved.get(key);
  if (known) return Promise.resolve(known);
  const pending = inFlight.get(key);
  if (pending) return pending;

  const promise = load(rawAppName, key)
    .catch(() => undefined)
    .then((path) => {
      if (path) resolved.set(key, path);
      inFlight.delete(key);
      return path;
    });
  inFlight.set(key, promise);
  return promise;
}

/** Returns the PNG path once it exists; undefined until then, so callers render a fallback immediately. */
export function useAppIcon(rawAppName: string | null): string | undefined {
  const [path, setPath] = useState<string | undefined>(() => resolved.get(cacheKey(rawAppName)));
  useEffect(() => {
    let active = true;
    getAppIconPath(rawAppName).then((result) => {
      if (active) setPath(result);
    });
    return () => {
      active = false;
    };
  }, [rawAppName]);
  return path;
}
