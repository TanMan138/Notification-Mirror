# Notification Mirror for Raycast

Browse, search and reply to the notifications mirrored from your Android phone,
for the times the Mac app was not open. It is optional: the Android and Mac apps
work without it.

## Set up

Set up the Android app first — it creates the Supabase project and table this
reads from. You also need [Raycast](https://www.raycast.com) and Node.js.

```bash
cd raycast
npm install
npm run dev
```

Open Raycast, run **Recent Notifications**, and fill in the two preferences:

| Preference | Value |
|---|---|
| Supabase Project URL | `https://<project-ref>.supabase.co` |
| Supabase Publishable Key | the `sb_publishable_…` key, never the service role key |

These are the same values the Android app uses. If you copy the URL from
`android/local.properties`, remove the backslash in `https\://`.

Once it shows up in Raycast you can stop `npm run dev`. To open it faster, give
the command an alias or hotkey (`⌘K` → **Configure Command**).

## What it does

- Lists notifications newest first, with app icons, 50 at a time up to 500.
- Filters by app or to ones not yet dismissed, and searches titles, messages and
  app names.
- Shows the full message in a detail pane.
- Replies to messaging notifications. The phone sends the reply, so it has to be
  online; the row shows whether it was sent or failed.
- Mutes an app and deletes its stored notifications. Unmute from the Mac menu bar.

| Action | Shortcut |
|---|---|
| Show or hide details | `⌘⇧D` |
| Reply | `⌘⇧R` |
| Dismiss on phone | `⌘D` |
| Refresh | `⌘R` |

Messages containing a one-time code get **Paste Code** as the first action, and
links get **Open Link**.

## Limits

- It loads when you open it or refresh. It does not push new notifications.
- It only shows what is still in the table. With the optional cleanup job from
  the [Android setup](../android/README.md), that is the last 24 hours.
- The app dropdown lists apps seen in the latest 1,000 notifications. Search
  covers the rest.

## Development

```bash
npm run lint
npm run build
```

`src/api.ts` holds all Supabase requests. Writes address a row by its `id`, never
by `notification_key`, which apps reuse for every message in a conversation.

Icons arrive from the phone as WebP and are converted to PNG with macOS `sips`,
then cached in the extension's support folder.
