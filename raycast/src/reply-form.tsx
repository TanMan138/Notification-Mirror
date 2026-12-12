import { Action, ActionPanel, Form, Icon, Toast, showToast, useNavigation } from "@raycast/api";
import { useEffect, useRef, useState } from "react";
import { Row, displayAppName, fetchReplyStatus, patchRow } from "./api";

const POLL_INTERVAL_MS = 2000;
const POLL_LIMIT_MS = 30000;

function delay(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, ms);
    signal.addEventListener(
      "abort",
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
  });
}

export function ReplyForm({ row, onSent }: { row: Row; onSent: () => void }) {
  const { pop } = useNavigation();
  const [text, setText] = useState("");
  const [error, setError] = useState<string | undefined>();
  const [submitting, setSubmitting] = useState(false);
  const busy = useRef(false);
  const abort = useRef(new AbortController());

  // Leaving the form stops the status poll.
  useEffect(() => {
    const controller = abort.current;
    return () => controller.abort();
  }, []);

  async function waitForPhone(toast: Toast): Promise<"sent" | "failed" | "timeout" | "aborted"> {
    const signal = abort.current.signal;
    const deadline = Date.now() + POLL_LIMIT_MS;
    while (Date.now() < deadline) {
      await delay(POLL_INTERVAL_MS, signal);
      if (signal.aborted) return "aborted";
      try {
        const status = await fetchReplyStatus(row.id, signal);
        if (status === "sent" || status === "failed") return status;
      } catch {
        if (signal.aborted) return "aborted";
        // A missed poll is not a verdict; keep waiting until the deadline.
      }
      toast.title = "Waiting for phone…";
    }
    return "timeout";
  }

  async function submit() {
    if (busy.current) return;
    const reply = text.trim();
    if (!reply) {
      setError("Type a reply first");
      return;
    }
    busy.current = true;
    setSubmitting(true);
    const toast = await showToast({ style: Toast.Style.Animated, title: "Sending reply…" });
    try {
      // Exactly what the Mac app's sendReply writes, addressed by primary key.
      await patchRow(row.id, { reply_text: reply, reply_status: "pending" });
    } catch (err) {
      toast.style = Toast.Style.Failure;
      toast.title = "Could not send the reply";
      toast.message = err instanceof Error ? err.message : String(err);
      busy.current = false;
      setSubmitting(false);
      return;
    }

    toast.title = "Waiting for phone…";
    onSent();
    const outcome = await waitForPhone(toast);
    if (outcome === "aborted") {
      toast.hide();
      return;
    }
    if (outcome === "sent") {
      toast.style = Toast.Style.Success;
      toast.title = "Reply sent";
      onSent();
      pop();
      return;
    }
    if (outcome === "failed") {
      toast.style = Toast.Style.Failure;
      toast.title = "Phone could not deliver the reply";
      onSent();
    } else {
      // No verdict in time. The reply is still pending on the phone, so the form
      // stays locked and closes: sending the same text again could deliver it twice.
      toast.style = Toast.Style.Success;
      toast.title = "Reply still pending";
      toast.message = "No confirmation after 30 s. Refresh the list to see the result.";
      onSent();
      pop();
      return;
    }
    busy.current = false;
    setSubmitting(false);
  }

  return (
    <Form
      navigationTitle={`Reply to ${row.title}`}
      isLoading={submitting}
      actions={
        <ActionPanel>
          {!submitting ? <Action.SubmitForm title="Send Reply" icon={Icon.Reply} onSubmit={submit} /> : null}
        </ActionPanel>
      }
    >
      <Form.Description title={displayAppName(row.app_name)} text={`${row.title}\n${row.body_text ?? ""}`.trim()} />
      <Form.TextArea
        id="reply"
        title="Reply"
        placeholder="Write a reply…"
        value={text}
        error={error}
        autoFocus
        onChange={(value) => {
          setText(value);
          if (error && value.trim()) setError(undefined);
        }}
        onBlur={() => {
          if (!text.trim()) setError("Type a reply first");
        }}
      />
    </Form>
  );
}
