import {
  Action,
  ActionPanel,
  Alert,
  Color,
  Icon,
  Image,
  Keyboard,
  List,
  Toast,
  confirmAlert,
  getPreferenceValues,
  openExtensionPreferences,
  showToast,
} from "@raycast/api";
import { getAvatarIcon, useCachedState, useFetch } from "@raycast/utils";
import { useMemo, useState } from "react";
import {
  MAX_ROWS,
  PAGE_SIZE,
  HttpError,
  Row,
  RowFilter,
  appNamesURL,
  classifyError,
  connection,
  displayAppName,
  listURL,
  muteApp,
  parseJSON,
  patchRow,
  urlProblem,
} from "./api";
import { useAppIcon } from "./icons";
import { ReplyForm } from "./reply-form";
import { absoluteTime, detectCode, detectURL, markdownText, relativeTime } from "./text";

const REPLY_TAGS: Record<string, { label: string; color: Color }> = {
  pending: { label: "Reply pending", color: Color.Orange },
  sent: { label: "Reply sent", color: Color.Green },
  failed: { label: "Reply failed", color: Color.Red },
};

function appIcon(path: string | undefined, displayName: string): Image.ImageLike {
  const avatar = getAvatarIcon(displayName);
  return path ? { source: path, fallback: avatar, mask: Image.Mask.RoundedRectangle } : avatar;
}

function dedupe(rows: Row[]): Row[] {
  const seen = new Set<string>();
  return rows.filter((row) => {
    const id = String(row.id);
    if (seen.has(id)) return false;
    seen.add(id);
    return true;
  });
}

export default function Command() {
  const { supabaseUrl } = getPreferenceValues<Preferences>();
  const problem = urlProblem(supabaseUrl);
  const { base, headers } = connection();

  const [dropdown, setDropdown] = useState("all");
  const [search, setSearch] = useState("");
  const [showDetail, setShowDetail] = useCachedState("show-detail", false);

  // Distinct apps for the dropdown. Display name -> every raw app_name behind it.
  const { data: appRows, revalidate: revalidateApps } = useFetch<{ app_name: string | null }[]>(appNamesURL(base), {
    headers,
    execute: !problem,
    keepPreviousData: true,
    parseResponse: parseJSON,
    onError: () => undefined,
  });
  const apps = useMemo(() => {
    const map = new Map<string, (string | null)[]>();
    for (const { app_name } of appRows ?? []) {
      const name = displayAppName(app_name);
      const raws = map.get(name) ?? [];
      if (!raws.includes(app_name)) raws.push(app_name);
      map.set(name, raws);
    }
    return [...map.entries()].sort(([a], [b]) => a.localeCompare(b));
  }, [appRows]);

  const filter: RowFilter = useMemo(() => {
    if (dropdown === "active") return { kind: "active" };
    if (dropdown.startsWith("app:")) {
      const displayName = dropdown.slice(4);
      const rawNames = apps.find(([name]) => name === displayName)?.[1] ?? [displayName];
      return { kind: "app", displayName, rawNames };
    }
    return { kind: "all" };
  }, [dropdown, apps]);

  const { data, isLoading, error, pagination, revalidate } = useFetch<Row[], Row[], Row[]>(
    (options) => listURL(base, filter, search, options.lastItem as Row | undefined),
    {
      headers,
      execute: !problem,
      keepPreviousData: true,
      initialData: [],
      parseResponse: parseJSON,
      mapResult: (result) => ({ data: dedupe(result), hasMore: result.length === PAGE_SIZE }),
      // Errors are shown as the empty view below instead of a toast.
      onError: () => undefined,
    },
  );

  const rows = useMemo(() => dedupe(data ?? []).slice(0, MAX_ROWS), [data]);
  const capped = rows.length >= MAX_ROWS;
  const listPagination = pagination ? { ...pagination, hasMore: pagination.hasMore && !capped } : undefined;
  const filtered = filter.kind !== "all" || search.trim() !== "";

  async function dismiss(row: Row) {
    const toast = await showToast({ style: Toast.Style.Animated, title: "Dismissing…" });
    try {
      await patchRow(row.id, { is_dismissed: true });
      toast.style = Toast.Style.Success;
      toast.title = "Dismissed on phone";
      revalidate();
    } catch (err) {
      toast.style = Toast.Style.Failure;
      toast.title = "Could not dismiss";
      toast.message = err instanceof Error ? err.message : String(err);
    }
  }

  async function mute(row: Row) {
    const app = displayAppName(row.app_name);
    if (
      !(await confirmAlert({
        title: `Mute ${app}?`,
        message: "Stored notifications from this app will be deleted. You can unmute it from the Mac menu bar.",
        primaryAction: { title: "Mute", style: Alert.ActionStyle.Destructive },
      }))
    )
      return;

    const toast = await showToast({ style: Toast.Style.Animated, title: `Muting ${app}…` });
    try {
      await muteApp(row.app_name);
      toast.style = Toast.Style.Success;
      toast.title = `Muted ${app}`;
      // Its dropdown entry goes away with its rows; do not stay filtered on it.
      if (dropdown === `app:${app}`) setDropdown("all");
      revalidate();
      revalidateApps();
    } catch (err) {
      toast.style = Toast.Style.Failure;
      toast.title = `Could not mute ${app}`;
      toast.message =
        err instanceof HttpError && err.status === 404
          ? "Re-run the setup SQL to create the muted apps table."
          : err instanceof Error
            ? err.message
            : String(err);
    }
  }

  const fixActions = (
    <ActionPanel>
      <Action title="Open Extension Preferences" icon={Icon.Gear} onAction={openExtensionPreferences} />
      {!problem ? <Action title="Try Again" icon={Icon.ArrowClockwise} onAction={revalidate} /> : null}
    </ActionPanel>
  );

  let emptyView = (
    <List.EmptyView
      icon={Icon.BellDisabled}
      title={filtered ? "No matching notifications" : "No notifications yet"}
      description={filtered ? "Try another search or filter." : "Nothing has been mirrored from your phone."}
    />
  );
  if (problem) {
    emptyView = (
      <List.EmptyView
        icon={Icon.Link}
        title="Check the Supabase Project URL"
        description={problem}
        actions={fixActions}
      />
    );
  } else if (error) {
    const kind = classifyError(error);
    emptyView =
      kind === "auth" ? (
        <List.EmptyView
          icon={Icon.Lock}
          title="Supabase rejected the request"
          description={`${error.message}\nCheck the publishable key, and that the anon role has the select grant on public.notifications.`}
          actions={fixActions}
        />
      ) : kind === "offline" ? (
        <List.EmptyView
          icon={Icon.WifiDisabled}
          title="Cannot reach Supabase"
          description="You look offline, or the project URL does not resolve."
          actions={fixActions}
        />
      ) : (
        <List.EmptyView
          icon={Icon.ExclamationMark}
          title="Could not load notifications"
          description={error.message}
          actions={fixActions}
        />
      );
  }

  const showRows = !problem && !error;

  return (
    <List
      isLoading={!problem && isLoading}
      isShowingDetail={showRows && showDetail && rows.length > 0}
      filtering={false}
      throttle
      onSearchTextChange={setSearch}
      pagination={showRows ? listPagination : undefined}
      searchBarPlaceholder="Search titles and messages"
      searchBarAccessory={
        <List.Dropdown tooltip="Filter notifications" value={dropdown} onChange={setDropdown}>
          <List.Dropdown.Item title="All" value="all" icon={Icon.Bell} />
          <List.Dropdown.Item title="Not Dismissed" value="active" icon={Icon.Circle} />
          <List.Dropdown.Section title="Apps">
            {apps.map(([name, raws]) => (
              <AppDropdownItem key={name} displayName={name} rawAppName={raws[0]} />
            ))}
          </List.Dropdown.Section>
        </List.Dropdown>
      }
    >
      {emptyView}
      {showRows
        ? rows.map((row) => (
            <NotificationItem
              key={String(row.id)}
              row={row}
              showDetail={showDetail}
              onToggleDetail={() => setShowDetail((value) => !value)}
              onDismiss={() => dismiss(row)}
              onMute={() => mute(row)}
              onRefresh={revalidate}
            />
          ))
        : null}
      {showRows && capped ? (
        <List.Item
          key="cap"
          icon={Icon.Info}
          title={`Showing latest ${MAX_ROWS}`}
          subtitle="Search or filter to find older notifications"
        />
      ) : null}
    </List>
  );
}

function AppDropdownItem({ displayName, rawAppName }: { displayName: string; rawAppName: string | null }) {
  const path = useAppIcon(rawAppName);
  return <List.Dropdown.Item title={displayName} value={`app:${displayName}`} icon={appIcon(path, displayName)} />;
}

function NotificationItem({
  row,
  showDetail,
  onToggleDetail,
  onDismiss,
  onMute,
  onRefresh,
}: {
  row: Row;
  showDetail: boolean;
  onToggleDetail: () => void;
  onDismiss: () => void;
  onMute: () => void;
  onRefresh: () => void;
}) {
  const app = displayAppName(row.app_name);
  const iconPath = useAppIcon(row.app_name);
  const icon = appIcon(iconPath, app);
  const code = detectCode(row.title, row.body_text);
  const link = detectURL(row.title, row.body_text);
  const replyTag = row.reply_status ? REPLY_TAGS[row.reply_status] : undefined;
  // A pending reply is already on its way to the phone; sending again could deliver it twice.
  const canReply = row.is_repliable === true && !row.is_dismissed && row.reply_status !== "pending";

  const accessories: List.Item.Accessory[] = [];
  if (replyTag) accessories.push({ tag: { value: replyTag.label, color: replyTag.color } });
  if (row.is_dismissed) accessories.push({ icon: Icon.BellDisabled, tooltip: "Dismissed" });
  accessories.push({ tag: app }, { text: relativeTime(row.created_at), tooltip: absoluteTime(row.created_at) });

  const body = row.body_text ?? "";
  const markdown = `## ${markdownText(row.title)}\n\n${body ? markdownText(body) : "_No message text_"}`;

  return (
    <List.Item
      icon={icon}
      title={row.title}
      subtitle={showDetail ? undefined : body}
      accessories={showDetail ? undefined : accessories}
      detail={
        <List.Item.Detail
          markdown={markdown}
          metadata={
            <List.Item.Detail.Metadata>
              <List.Item.Detail.Metadata.Label title="App" text={app} icon={icon} />
              <List.Item.Detail.Metadata.Label
                title="Received"
                text={`${absoluteTime(row.created_at)} (${relativeTime(row.created_at)})`}
              />
              <List.Item.Detail.Metadata.Label title="Dismissed" text={row.is_dismissed ? "Yes" : "No"} />
              {replyTag ? (
                <List.Item.Detail.Metadata.TagList title="Reply">
                  <List.Item.Detail.Metadata.TagList.Item text={replyTag.label} color={replyTag.color} />
                </List.Item.Detail.Metadata.TagList>
              ) : null}
              {row.reply_text ? <List.Item.Detail.Metadata.Label title="Reply Text" text={row.reply_text} /> : null}
            </List.Item.Detail.Metadata>
          }
        />
      }
      actions={
        <ActionPanel>
          {code ? (
            <ActionPanel.Section>
              <Action.Paste title={`Paste Code ${code}`} content={code} />
              <Action.CopyToClipboard title="Copy Code" content={code} />
            </ActionPanel.Section>
          ) : null}
          <ActionPanel.Section>
            {canReply ? (
              <Action.Push
                title="Reply"
                icon={Icon.Reply}
                shortcut={{ modifiers: ["cmd", "shift"], key: "r" }}
                target={<ReplyForm row={row} onSent={onRefresh} />}
              />
            ) : null}
            {link ? <Action.OpenInBrowser title="Open Link" url={link} /> : null}
            {body ? <Action.CopyToClipboard title="Copy Message" content={body} /> : null}
            <Action.CopyToClipboard title="Copy Title" content={row.title} />
            <Action
              title={showDetail ? "Hide Details" : "Show Details"}
              icon={Icon.Sidebar}
              shortcut={{ modifiers: ["cmd", "shift"], key: "d" }}
              onAction={onToggleDetail}
            />
          </ActionPanel.Section>
          <ActionPanel.Section>
            <Action title={`Mute ${app}`} icon={Icon.BellDisabled} onAction={onMute} />
            {!row.is_dismissed ? (
              <Action
                title="Dismiss on Phone"
                icon={Icon.XMarkCircle}
                shortcut={{ modifiers: ["cmd"], key: "d" }}
                onAction={onDismiss}
              />
            ) : null}
            <Action
              title="Refresh"
              icon={Icon.ArrowClockwise}
              shortcut={Keyboard.Shortcut.Common.Refresh}
              onAction={onRefresh}
            />
          </ActionPanel.Section>
        </ActionPanel>
      }
    />
  );
}
