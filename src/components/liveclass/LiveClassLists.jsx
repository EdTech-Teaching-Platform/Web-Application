// Live class lists, shared by the real pages (data from services/liveClassApi)
// and the dev demo (sample data). Views only: no data loading here.
import { useState } from "react";
import Button from "../ui/Button";
import Modal from "../ui/Modal";
import { VideoIcon } from "../ui/icons";
import { DURATIONS, classChanges, durationMinutes, toLocalInput, whenLabel } from "../../services/liveClassTime";
import { gradesLabel } from "../../services/liveClassEligibility";

// Shown when a student tries to join a class that isn't for their school class
// (the live-class function refuses it too: code "not_eligible").
export function NotEligibleModal({ open, message, onClose, action }) {
  return (
    <Modal open={open} onClose={onClose} title="You're not eligible for this class"
      footer={action || <Button onClick={onClose}>OK</Button>}>
      <div className="flex gap-3">
        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-danger/10 text-lg text-danger" aria-hidden="true">!</span>
        <div className="text-sm leading-6 text-text/70">
          <p>{message || "This live class isn't for your class, so you can't join it."}</p>
          <p className="mt-2 text-text/55">If your class is wrong, update it in your profile. If you think this is a mistake, contact your teacher.</p>
        </div>
      </div>
    </Modal>
  );
}

const dateTime = (value) => {
  const d = new Date(value);
  return Number.isNaN(d.getTime()) ? "" : d.toLocaleString([], { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit" });
};
const minutesBetween = (a, b) => Math.max(0, Math.round((new Date(b) - new Date(a)) / 60000));

function Badge({ live, children }) {
  return (
    <span className={`inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-semibold ${live ? "bg-danger text-white" : "bg-primary/10 text-primary"}`}>
      {live && <span className="h-1.5 w-1.5 animate-pulse rounded-full bg-white" />}{children}
    </span>
  );
}

function Empty({ title, body }) {
  return (
    <div className="rounded-2xl border border-dashed border-text/15 bg-white px-6 py-12 text-center">
      <span className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-primary/10 text-primary"><VideoIcon /></span>
      <p className="mt-3 font-semibold text-text">{title}</p>
      <p className="mt-1 text-sm text-text/55">{body}</p>
    </div>
  );
}

function ClassCard({ session, right, meta }) {
  return (
    <li className="flex flex-col gap-3 rounded-2xl bg-white p-4 shadow-sm sm:flex-row sm:items-center sm:justify-between sm:p-5">
      <div className="min-w-0">
        <p className="text-xs font-semibold uppercase tracking-wide text-text/45">{session.course_title || "Live class"}</p>
        <p className="mt-0.5 truncate font-display text-lg font-semibold text-text">{session.title}</p>
        <p className="mt-1 text-sm text-text/55">{meta}</p>
      </div>
      <div className="flex shrink-0 items-center gap-2">{right}</div>
    </li>
  );
}

function Status({ loading, error, onRetry }) {
  if (loading) return <p className="py-10 text-center text-sm text-text/50" role="status">Loading live classes…</p>;
  if (error) return (
    <div className="rounded-2xl bg-danger/10 px-5 py-4 text-sm text-danger" role="alert">
      {error} {onRetry && <button type="button" className="ml-2 font-semibold underline" onClick={onRetry}>Try again</button>}
    </div>
  );
  return null;
}

// Student: "Upcoming" (enrolled courses) and "My live classes" (classes they attended).
export function StudentLiveClassesView({ upcoming = [], mine = [], loading, error, onRetry, onJoin, now = new Date(), initialTab = "upcoming" }) {
  const [tab, setTab] = useState(initialTab);
  const [blocked, setBlocked] = useState(null); // the class a student can't join
  const join = (s) => (s.eligible === false ? setBlocked(s) : onJoin(s));
  const tabClass = (key) => `rounded-full px-4 py-2 text-sm font-semibold ${tab === key ? "bg-white text-text shadow-sm" : "text-text/60"}`;
  return (
    <div className="mx-auto max-w-4xl px-4 py-8 sm:px-6">
      <h1 className="font-display text-2xl font-bold text-text">Live classes</h1>
      <p className="mt-1 text-sm text-text/55">Watch your teacher live and ask questions in the chat. Classes you attend are listed under My live classes.</p>
      <div className="mt-6 inline-flex gap-1 rounded-full bg-text/5 p-1" role="tablist">
        <button type="button" role="tab" aria-selected={tab === "upcoming"} className={tabClass("upcoming")} onClick={() => setTab("upcoming")}>Upcoming ({upcoming.length})</button>
        <button type="button" role="tab" aria-selected={tab === "mine"} className={tabClass("mine")} onClick={() => setTab("mine")}>My live classes ({mine.length})</button>
      </div>
      <div className="mt-5">
        <Status loading={loading} error={error} onRetry={onRetry} />
        {!loading && !error && tab === "upcoming" && (upcoming.length === 0
          ? <Empty title="No upcoming live classes" body="When a teacher of your courses schedules a class, it shows up here." />
          : <ul className="space-y-3">{upcoming.map((s) => (
            <ClassCard key={s.id} session={s}
              meta={`${dateTime(s.scheduled_start)} · ${minutesBetween(s.scheduled_start, s.scheduled_end)} min${s.course_grades?.length ? ` · For ${gradesLabel(s.course_grades)}` : ""}`}
              right={<>
                {s.eligible === false && <span className="rounded-full bg-text/5 px-2.5 py-1 text-xs font-semibold text-text/60">Not for your class</span>}
                {s.status === "live"
                  ? <><Badge live>Live</Badge><Button onClick={() => join(s)}>Join class</Button></>
                  : <Badge>{whenLabel(s, now)}</Badge>}
              </>} />
          ))}</ul>)}
        {!loading && !error && tab === "mine" && (mine.length === 0
          ? <Empty title="No live classes yet" body="Classes you join appear here." />
          : <ul className="space-y-3">{mine.map((s) => (
            <ClassCard key={s.id} session={s}
              meta={`Attended ${dateTime(s.attended_at || s.actual_start || s.scheduled_start)}`}
              right={<span className="rounded-full bg-emerald-50 px-2.5 py-1 text-xs font-semibold text-emerald-700">Attended</span>} />
          ))}</ul>)}
      </div>
      <NotEligibleModal open={Boolean(blocked)} message={blocked?.not_eligible_message} onClose={() => setBlocked(null)} />
    </div>
  );
}

const fieldClass = "mt-1.5 w-full rounded-xl border border-text/15 px-3 py-2.5 text-sm outline-none focus:border-primary focus:ring-2 focus:ring-primary/30 disabled:opacity-60";

// Teacher: edit one of their classes. A live class keeps its course and start time.
function EditClassModal({ session, courses, onClose, onSave }) {
  const live = session.status === "live";
  const [form, setForm] = useState({ course_id: session.course_id || "", title: session.title || "", description: session.description || "", scheduled_start: toLocalInput(session.scheduled_start), duration_minutes: durationMinutes(session) });
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const set = (key) => (e) => setForm((f) => ({ ...f, [key]: e.target.value }));
  const durations = DURATIONS.includes(Number(form.duration_minutes)) ? DURATIONS : [...DURATIONS, Number(form.duration_minutes)].sort((a, b) => a - b);
  const courseOptions = courses.some((c) => c.id === session.course_id) ? courses : [{ id: session.course_id, title: session.course_title || "Current course" }, ...courses];

  async function save() {
    if (form.title.trim().length < 3 || !form.scheduled_start) { setError("Enter a title (3+ characters) and a start time."); return; }
    const changes = classChanges(session, form);
    if (Object.keys(changes).length === 0) { onClose(); return; }
    setSaving(true); setError("");
    try { await onSave(changes); onClose(); } catch (err) { setError(err?.message || "Couldn't save the changes."); } finally { setSaving(false); }
  }

  return (
    <Modal open onClose={onClose} title="Edit live class" footer={<>
      <Button variant="secondary" onClick={onClose}>Cancel</Button>
      <Button onClick={save} disabled={saving}>{saving ? "Saving…" : "Save changes"}</Button>
    </>}>
      <div className="grid gap-3 sm:grid-cols-2">
        {live && <p className="text-sm text-text/60 sm:col-span-2">This class is live, so only the title, description and duration can change.</p>}
        <label className="block text-sm font-semibold text-text sm:col-span-2">Course
          <select value={form.course_id} onChange={set("course_id")} disabled={live} className={fieldClass}>
            {courseOptions.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}
          </select>
        </label>
        <label className="block text-sm font-semibold text-text sm:col-span-2">Title
          <input value={form.title} onChange={set("title")} maxLength={150} className={fieldClass} />
        </label>
        <label className="block text-sm font-semibold text-text sm:col-span-2">Description (optional)
          <textarea value={form.description} onChange={set("description")} maxLength={2000} rows={3} className={fieldClass} />
        </label>
        <label className="block text-sm font-semibold text-text">Starts at
          <input type="datetime-local" value={form.scheduled_start} onChange={set("scheduled_start")} disabled={live} className={fieldClass} />
        </label>
        <label className="block text-sm font-semibold text-text">Duration
          <select value={form.duration_minutes} onChange={set("duration_minutes")} className={fieldClass}>
            {durations.map((m) => <option key={m} value={m}>{m} minutes</option>)}
          </select>
        </label>
        {error && <p className="rounded-xl bg-danger/10 px-4 py-3 text-sm text-danger sm:col-span-2" role="alert">{error}</p>}
      </div>
    </Modal>
  );
}

const TEACHER_CONFIRM = {
  cancel: { title: "Cancel this class?", body: "Students will no longer see it under Upcoming. It stays in Past classes as cancelled.", label: "Cancel class" },
  delete: { title: "Delete this class?", body: "It will be removed completely and can't be brought back. To keep a record, cancel it instead.", label: "Delete class" },
};

const smallButton = "rounded-xl border border-text/15 px-3 py-2 text-sm font-semibold text-text/70 hover:bg-text/5";
const smallDanger = "rounded-xl border border-danger/30 px-3 py-2 text-sm font-semibold text-danger hover:bg-danger/10";

// Teacher: schedule a class for one of their courses, start, edit, cancel or
// delete it, see past classes.
export function TeacherLiveClassesView({ courses = [], upcoming = [], past = [], loading, error, onRetry, onSchedule, onStart, onUpdate, onCancel, onDelete, now = new Date() }) {
  const [editing, setEditing] = useState(null);
  const [confirm, setConfirm] = useState(null); // { kind: "cancel" | "delete", session }
  const [busy, setBusy] = useState(false);
  const [actionError, setActionError] = useState("");
  async function runConfirm() {
    setBusy(true); setActionError("");
    try { await (confirm.kind === "cancel" ? onCancel : onDelete)(confirm.session); setConfirm(null); }
    catch (err) { setActionError(err?.message || "That didn't work. Try again."); } finally { setBusy(false); }
  }
  const ask = (kind, session) => { setActionError(""); setConfirm({ kind, session }); };
  const [form, setForm] = useState({ course_id: "", title: "", description: "", scheduled_start: "", duration_minutes: 60 });
  const [saving, setSaving] = useState(false);
  const [formError, setFormError] = useState("");
  const set = (key) => (e) => setForm((f) => ({ ...f, [key]: e.target.value }));

  async function submit(event) {
    event.preventDefault();
    if (!form.course_id || form.title.trim().length < 3 || !form.scheduled_start) { setFormError("Choose a course, a title (3+ characters) and a start time."); return; }
    setSaving(true); setFormError("");
    try {
      await onSchedule({ ...form, title: form.title.trim(), description: form.description.trim(), scheduled_start: new Date(form.scheduled_start).toISOString(), duration_minutes: Number(form.duration_minutes) });
      setForm((f) => ({ ...f, title: "", description: "", scheduled_start: "" }));
    } catch (err) { setFormError(err?.message || "Couldn't schedule the class."); } finally { setSaving(false); }
  }

  const field = fieldClass;
  return (
    <div className="mx-auto max-w-5xl px-4 py-8 sm:px-6">
      <h1 className="font-display text-2xl font-bold text-text">Live classes</h1>
      <p className="mt-1 text-sm text-text/55">Schedule a lecture for a course. Enrolled students see it under Upcoming, then watch live and chat.</p>

      <form onSubmit={submit} className="mt-6 grid gap-3 rounded-2xl bg-white p-5 shadow-sm sm:grid-cols-2" noValidate>
        <h2 className="font-semibold text-text sm:col-span-2">Schedule a class</h2>
        <label className="block text-sm font-semibold text-text">Course
          <select value={form.course_id} onChange={set("course_id")} className={field}>
            <option value="">Choose a course</option>
            {courses.map((c) => <option key={c.id} value={c.id}>{c.title}{c.grades?.length ? ` (${gradesLabel(c.grades)})` : ""}</option>)}
          </select>
          {(() => {
            const grades = courses.find((c) => c.id === form.course_id)?.grades;
            return form.course_id ? <span className="mt-1 block text-xs font-normal text-text/55">{grades?.length ? `Only ${gradesLabel(grades)} students can join.` : "No class set on this course: every enrolled student can join."}</span> : null;
          })()}
        </label>
        <label className="block text-sm font-semibold text-text">Title
          <input value={form.title} onChange={set("title")} maxLength={150} placeholder="e.g. Chapter 4: Quadratic equations" className={field} />
        </label>
        <label className="block text-sm font-semibold text-text">Starts at
          <input type="datetime-local" value={form.scheduled_start} onChange={set("scheduled_start")} className={field} />
        </label>
        <label className="block text-sm font-semibold text-text">Duration
          <select value={form.duration_minutes} onChange={set("duration_minutes")} className={field}>
            {DURATIONS.map((m) => <option key={m} value={m}>{m} minutes</option>)}
          </select>
        </label>
        <label className="block text-sm font-semibold text-text sm:col-span-2">Description (optional)
          <textarea value={form.description} onChange={set("description")} maxLength={2000} rows={2} placeholder="What the class covers" className={field} />
        </label>
        {formError && <p className="rounded-xl bg-danger/10 px-4 py-3 text-sm text-danger sm:col-span-2" role="alert">{formError}</p>}
        <div className="sm:col-span-2"><Button type="submit" disabled={saving}>{saving ? "Scheduling…" : "Schedule class"}</Button></div>
      </form>

      <div className="mt-6">
        <Status loading={loading} error={error} onRetry={onRetry} />
        {!loading && !error && (
          <>
            <h2 className="mb-3 font-semibold text-text">Upcoming</h2>
            {upcoming.length === 0 ? <Empty title="Nothing scheduled" body="Schedule a class above." /> : (
              <ul className="space-y-3">{upcoming.map((s) => (
                <ClassCard key={s.id} session={s} meta={`${dateTime(s.scheduled_start)} · ${minutesBetween(s.scheduled_start, s.scheduled_end)} min`}
                  right={<>{s.status === "live" ? <Badge live>Live</Badge> : <Badge>{whenLabel(s, now)}</Badge>}
                    {onUpdate && <button type="button" className={smallButton} onClick={() => setEditing(s)} aria-label={`Edit ${s.title}`}>Edit</button>}
                    {s.status === "scheduled" && onCancel && <button type="button" className={smallButton} onClick={() => ask("cancel", s)} aria-label={`Cancel ${s.title}`}>Cancel</button>}
                    {s.status === "scheduled" && onDelete && <button type="button" className={smallDanger} onClick={() => ask("delete", s)} aria-label={`Delete ${s.title}`}>Delete</button>}
                    <Button onClick={() => onStart(s)}>{s.status === "live" ? "Rejoin" : "Start class"}</Button></>} />
              ))}</ul>
            )}
            <h2 className="mb-3 mt-8 font-semibold text-text">Past classes</h2>
            {past.length === 0 ? <Empty title="No past classes" body="Ended classes appear here." /> : (
              <ul className="space-y-3">{past.map((s) => (
                <ClassCard key={s.id} session={s} meta={`${s.status === "cancelled" ? "Cancelled" : "Held"} ${dateTime(s.actual_start || s.scheduled_start)}`}
                  right={<>
                    <span className="rounded-full bg-text/5 px-2.5 py-1 text-xs font-semibold text-text/60">{s.status === "cancelled" ? "Cancelled" : "Ended"}</span>
                    {s.status === "cancelled" && onDelete && <button type="button" className={smallDanger} onClick={() => ask("delete", s)} aria-label={`Delete ${s.title}`}>Delete</button>}
                  </>} />
              ))}</ul>
            )}
          </>
        )}
      </div>

      {editing && <EditClassModal session={editing} courses={courses} onClose={() => setEditing(null)} onSave={(changes) => onUpdate(editing, changes)} />}
      <Modal open={Boolean(confirm)} onClose={() => !busy && setConfirm(null)} title={confirm ? TEACHER_CONFIRM[confirm.kind].title : ""} footer={<>
        <Button variant="secondary" onClick={() => setConfirm(null)} disabled={busy}>Keep it</Button>
        <Button onClick={runConfirm} disabled={busy}>{busy ? "Working…" : confirm ? TEACHER_CONFIRM[confirm.kind].label : ""}</Button>
      </>}>
        <p className="text-sm text-text/60">{confirm ? `"${confirm.session.title}": ${TEACHER_CONFIRM[confirm.kind].body}` : ""}</p>
        {actionError && <p className="mt-3 rounded-xl bg-danger/10 px-4 py-3 text-sm text-danger" role="alert">{actionError}</p>}
      </Modal>
    </div>
  );
}
