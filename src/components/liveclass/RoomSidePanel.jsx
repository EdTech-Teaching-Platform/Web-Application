// Chat and people panels for the meeting layout.
//   ChatView / PeopleList: presentational (also used by the dev demo).
//   HmsChat: ChatView wired to 100ms broadcast messages.
import { useEffect, useRef, useState } from "react";
import { selectHMSMessages } from "@100mslive/hms-video-store";
import { hmsActions, useHmsStore } from "../../services/hms/hmsClient";

function timeLabel(value) {
  const date = value instanceof Date ? value : new Date(value);
  return Number.isNaN(date.getTime()) ? "" : date.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
}

const initials = (name) => String(name || "?").split(/\s+/).filter(Boolean).slice(0, 2).map((p) => p[0].toUpperCase()).join("") || "?";

// messages: [{ id, senderName, senderRole, message, time, isTeacher }]
export function ChatView({ messages, onSend, placeholder = "Send a message to everyone" }) {
  const [text, setText] = useState("");
  const [error, setError] = useState("");
  const listRef = useRef(null);

  useEffect(() => {
    const el = listRef.current;
    if (el) el.scrollTop = el.scrollHeight;
  }, [messages.length]);

  async function send(event) {
    event.preventDefault();
    const value = text.trim().slice(0, 1000);
    if (!value) return;
    setError("");
    try {
      await onSend(value);
      setText("");
    } catch {
      setError("Message not sent. Try again.");
    }
  }

  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <p className="mx-4 mt-3 rounded-lg bg-black/5 px-3 py-2 text-xs text-black/60">Messages can only be seen by people in the class and are deleted when it ends.</p>
      <div ref={listRef} className="min-h-0 flex-1 space-y-3 overflow-y-auto px-4 py-3" aria-live="polite">
        {messages.length === 0 && <p className="pt-6 text-center text-sm text-black/45">No messages yet.</p>}
        {messages.map((m) => (
          <div key={m.id} className="text-sm">
            <div className="flex items-baseline gap-2">
              <span className={`font-semibold ${m.isTeacher ? "text-[#1a73e8]" : "text-black/85"}`}>{m.senderName || "Someone"}</span>
              {m.isTeacher && <span className="rounded bg-[#e8f0fe] px-1.5 text-[10px] font-semibold uppercase text-[#1a73e8]">Teacher</span>}
              <span className="text-[11px] text-black/45">{timeLabel(m.time)}</span>
            </div>
            <p className="mt-0.5 whitespace-pre-wrap break-words text-black/80">{String(m.message ?? "")}</p>
          </div>
        ))}
      </div>
      <form onSubmit={send} className="m-3 flex items-center gap-2 rounded-full bg-black/5 py-1 pl-4 pr-1">
        <input value={text} onChange={(e) => setText(e.target.value)} maxLength={1000} aria-label="Message the class" placeholder={placeholder}
          className="min-w-0 flex-1 bg-transparent py-2 text-sm text-black outline-none placeholder:text-black/45" />
        <button type="submit" disabled={!text.trim()} aria-label="Send message"
          className="flex h-9 w-9 items-center justify-center rounded-full text-[#1a73e8] hover:bg-black/5 disabled:text-black/25">
          <svg viewBox="0 0 24 24" className="h-5 w-5" fill="currentColor" aria-hidden="true"><path d="M3 20.5V14l9-2-9-2V3.5L22 12z" /></svg>
        </button>
      </form>
      {error && <p className="px-4 pb-3 text-xs text-red-600" role="alert">{error}</p>}
    </div>
  );
}

export function HmsChat({ hostRoles = [] }) {
  const messages = useHmsStore(selectHMSMessages);
  const chat = messages
    .filter((m) => !m.type || m.type === "chat")
    .map((m) => ({ ...m, isTeacher: hostRoles.includes(String(m.senderRole || "").toLowerCase()) }));
  return <ChatView messages={chat} onSend={(value) => hmsActions().sendBroadcastMessage(value)} />;
}

// people: [{ id, name, roleName, isLocal, isTeacher, handRaised, away }]
// onLowerHand(person): shown to the teacher next to each raised hand.
export function PeopleList({ people, onLowerHand }) {
  const hands = people.filter((p) => p.handRaised && !p.isTeacher);
  const teachers = people.filter((p) => p.isTeacher);
  const students = people.filter((p) => !p.isTeacher);
  const row = (p, action) => (
    <li key={p.id} className="flex items-center gap-3 px-4 py-2">
      <span className={`flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-xs font-bold text-white ${p.isTeacher ? "bg-[#1a73e8]" : "bg-[#5f6368]"}`}>{initials(p.name)}</span>
      <span className="min-w-0 flex-1 truncate text-sm text-black/85">
        {p.name}{p.isLocal ? " (You)" : ""}
        {p.away && <span className="ml-1.5 rounded bg-black/5 px-1.5 text-[10px] font-semibold uppercase text-black/55">Away</span>}
      </span>
      {p.handRaised && !action && <span aria-label="Hand raised" title="Hand raised">✋</span>}
      {action}
    </li>
  );
  return (
    <div className="min-h-0 flex-1 overflow-y-auto py-2">
      {hands.length > 0 && (
        <>
          <p className="px-4 pb-1 pt-2 text-[11px] font-semibold uppercase tracking-wide text-[#b06000]">Raised hands ({hands.length})</p>
          <ul className="mx-2 rounded-xl bg-[#fef7e0]">{hands.map((p) => row(p, onLowerHand
            ? <button type="button" onClick={() => onLowerHand(p)} className="shrink-0 rounded-full border border-black/15 bg-white px-2.5 py-1 text-xs font-semibold hover:bg-black/5">Lower hand</button>
            : <span aria-label="Hand raised">✋</span>))}</ul>
        </>
      )}
      <p className="px-4 pb-1 pt-3 text-[11px] font-semibold uppercase tracking-wide text-black/45">Teacher</p>
      <ul>{teachers.map((p) => row(p))}</ul>
      <p className="px-4 pb-1 pt-3 text-[11px] font-semibold uppercase tracking-wide text-black/45">Students ({students.length})</p>
      <ul>{students.map((p) => row(p))}</ul>
    </div>
  );
}
