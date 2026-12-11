// 100ms room codes. A room code (e.g. "abc-defg-hij") joins one 100ms room
// with one role (teacher / student), set up in the 100ms dashboard. People
// often paste the whole meeting link instead
// (https://<subdomain>.app.100ms.live/meeting/abc-defg-hij), so both work.
//
// Local setup: put the codes in .env (never commit it):
//   VITE_HMS_TEACHER_ROOM_CODE=...   the room's host / teacher code
//   VITE_HMS_STUDENT_ROOM_CODE=...   the same room's student / guest code
// VITE_ values end up in the browser bundle, so this is for local testing
// only. For production, tokens must come from a server that checks who the
// user is (see docs/LIVE_CLASS_100MS.md).

const CODE = /^[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}$/;

export function parseRoomCode(input) {
  const raw = String(input ?? "").trim();
  if (!raw) return null;
  let candidate = raw;
  if (/^https?:\/\//i.test(raw)) {
    try {
      const parts = new URL(raw).pathname.split("/").filter(Boolean);
      candidate = parts[parts.length - 1] || "";
    } catch {
      return null;
    }
  }
  candidate = candidate.toLowerCase();
  return CODE.test(candidate) ? candidate : null;
}

export function defaultRoomCode(role, env = import.meta.env) {
  const value = role === "teacher" ? env?.VITE_HMS_TEACHER_ROOM_CODE : env?.VITE_HMS_STUDENT_ROOM_CODE;
  return parseRoomCode(value) || "";
}

// Display name for the room: profile name, else the part of the email before @.
export function displayNameFor(user) {
  const name = String(user?.name ?? "").trim();
  if (name) return name.slice(0, 60);
  const email = String(user?.email ?? "");
  return email.includes("@") ? email.split("@")[0].slice(0, 60) : "Guest";
}
