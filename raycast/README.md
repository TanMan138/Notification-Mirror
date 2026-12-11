# Notification Mirror for Raycast

Shows the last 10 notifications mirrored from your Android phone, so you can check
them without opening the Mac app.

## Run it

```bash
cd raycast
npm install
npm run dev
```

Open Raycast, run **Recent Notifications**, and fill in the two preferences with the
same values the apps use (`SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`).

## Actions

- **Copy Message / Copy Title**
- **Dismiss on Phone** (`⌘D`) — marks the row dismissed; the phone then clears it.
- **Refresh** (`⌘R`)

The list is a pull, not a push: it updates when you open the command.
