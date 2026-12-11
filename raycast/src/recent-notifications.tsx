import { Action, ActionPanel, Color, Icon, List, Toast, getPreferenceValues, showToast, Keyboard } from "@raycast/api";
import { useFetch } from "@raycast/utils";

const LIMIT = 10;

interface Row {
  // bigint on projects from the documented SQL, uuid on older ones.
  id: string | number;
  notification_key: string;
  app_name: string | null;
  title: string;
  body_text: string | null;
  is_dismissed: boolean;
  created_at: string;
}

// Same rule as the Mac app's Config.swift: host-only values get https://.
function baseURL(raw: string): string {
  const trimmed = raw.trim().replace(/\/+$/, "");
  return /^https?:\/\//i.test(trimmed) ? trimmed : `https://${trimmed}`;
}

function relativeTime(iso: string): string {
  const seconds = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 1000));
  if (seconds < 60) return "just now";
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  return `${Math.floor(hours / 24)} d ago`;
}

export default function Command() {
  const { supabaseUrl, supabaseKey } = getPreferenceValues<Preferences>();
  const base = baseURL(supabaseUrl);
  const headers = { apikey: supabaseKey, Authorization: `Bearer ${supabaseKey}` };

  const query = new URLSearchParams({
    select: "id,notification_key,app_name,title,body_text,is_dismissed,created_at",
    order: "created_at.desc",
    limit: String(LIMIT),
  });

  const { data, isLoading, revalidate } = useFetch<Row[]>(`${base}/rest/v1/notifications?${query}`, {
    headers,
    keepPreviousData: true,
    failureToastOptions: { title: "Could not load notifications" },
  });

  // Filter on the primary key, never notification_key: messaging apps reuse one
  // key for a whole conversation, so the key would dismiss the entire history.
  async function dismiss(row: Row) {
    const toast = await showToast({ style: Toast.Style.Animated, title: "Dismissing…" });
    try {
      const response = await fetch(`${base}/rest/v1/notifications?id=eq.${encodeURIComponent(String(row.id))}`, {
        method: "PATCH",
        headers: { ...headers, "Content-Type": "application/json" },
        body: JSON.stringify({ is_dismissed: true }),
      });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      toast.style = Toast.Style.Success;
      toast.title = "Dismissed on phone";
      revalidate();
    } catch (error) {
      toast.style = Toast.Style.Failure;
      toast.title = "Could not dismiss";
      toast.message = error instanceof Error ? error.message : String(error);
    }
  }

  return (
    <List isLoading={isLoading} isShowingDetail={false} searchBarPlaceholder="Filter recent notifications">
      <List.EmptyView
        icon={Icon.BellDisabled}
        title="No notifications yet"
        description="Nothing has been mirrored from your phone."
      />
      {(data ?? []).map((row) => {
        const app = row.app_name?.trim() || "Unknown";
        return (
          <List.Item
            key={String(row.id)}
            icon={row.is_dismissed ? { source: Icon.BellDisabled, tintColor: Color.SecondaryText } : Icon.Bell}
            title={row.title}
            subtitle={row.body_text ?? ""}
            keywords={[app, row.body_text ?? ""]}
            accessories={[{ tag: app }, { text: relativeTime(row.created_at), tooltip: row.created_at }]}
            actions={
              <ActionPanel>
                {row.body_text ? <Action.CopyToClipboard title="Copy Message" content={row.body_text} /> : null}
                <Action.CopyToClipboard title="Copy Title" content={row.title} />
                {!row.is_dismissed ? (
                  <Action
                    title="Dismiss on Phone"
                    icon={Icon.XMarkCircle}
                    shortcut={{ modifiers: ["cmd"], key: "d" }}
                    onAction={() => dismiss(row)}
                  />
                ) : null}
                <Action
                  title="Refresh"
                  icon={Icon.ArrowClockwise}
                  shortcut={Keyboard.Shortcut.Common.Refresh}
                  onAction={revalidate}
                />
              </ActionPanel>
            }
          />
        );
      })}
    </List>
  );
}
