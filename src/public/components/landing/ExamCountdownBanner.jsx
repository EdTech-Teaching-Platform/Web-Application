// Board-exam countdown banner (landing page, right after the hero + tape
// bands). One calm dark panel with:
//   • a live flip-clock (each card turns like a calendar page when its number changes)
//   • a dynamic headline ("Boards are N days away")
//   • a prep roadmap: Chapter tests → Full-length mocks → Revision → Boards,
//     with a progress line that fills and a highlighted "you are here" marker
//
// Dates are suggestions for urgency/pacing only — official CBSE dates may
// change, and the footnote says so. Update BOARD_EXAM_START (and the phase
// end dates) each academic year.
import { useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import { CheckCircleIcon, ClockIcon, TargetIcon } from "../../../components/ui/icons";
import { PillButton, Reveal } from "./LandingUI";

const SHELL = "mx-auto w-full max-w-[1200px] px-5 sm:px-8";

const ist = (d) => new Date(`${d}T00:00:00+05:30`).getTime();

const BOARD_EXAM_START = ist("2027-02-15");
const ROADMAP_START = ist("2026-10-01");

// Each phase ends where the next begins. The last phase ends on exam day.
const PHASES = [
  { label: "Chapter-wise tests", short: "Chapters", note: "Till 15 Dec", end: ist("2026-12-15") },
  { label: "Full-length mocks", short: "Mocks", note: "Till 31 Jan", end: ist("2027-02-01") },
  { label: "Revision & reports", short: "Revision", note: "Till 14 Feb", end: BOARD_EXAM_START },
];

const DAY = 86400;

function useNow() {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, []);
  return now;
}

const pad2 = (v) => String(v).padStart(2, "0");
const prefersReducedMotion = () => typeof window !== "undefined" && !!window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;

// One half of a flip card (top or bottom of the number). The number is laid out
// at full card height and clipped, so the two halves always line up.
function Half({ pos, text, className = "", shade = "" }) {
  const top = pos === "top";
  return (
    <span className={`absolute inset-x-0 ${top ? "top-0" : "bottom-0"} h-1/2 overflow-hidden bg-inherit ${className}`}>
      <span className={`absolute inset-x-0 ${top ? "top-0" : "bottom-0"} grid h-[200%] place-items-center`}>{text}</span>
      {top && <span className="absolute inset-0 bg-white/[0.10]" />}
      {shade && <span className={`absolute inset-0 bg-black ${shade}`} />}
    </span>
  );
}

// Calendar-style page flip. When the value changes, the old top half folds down
// over the hinge and the new bottom half drops into place, like turning a page.
// The new number sits underneath the whole time, so nothing ever blinks.
function FlipValue({ value }) {
  const [view, setView] = useState({ cur: value, prev: value, key: 0, flipping: false });
  if (value !== view.cur) {
    // derived from props during render (React-approved): start a flip
    setView({ cur: value, prev: view.cur, key: view.key + 1, flipping: !prefersReducedMotion() });
  }
  const cur = pad2(view.cur);
  const prev = pad2(view.prev);

  return (
    <span className="absolute inset-0 bg-inherit" style={{ perspective: 520 }} aria-hidden="true">
      <Half pos="top" text={cur} />
      <Half pos="bottom" text={view.flipping ? prev : cur} />
      {view.flipping && (
        <>
          <Half key={`t${view.key}`} pos="top" text={prev} className="ul-leaf-top z-10" shade="ul-shade-top" />
          <Half
            key={`b${view.key}`}
            pos="bottom"
            text={cur}
            className="ul-leaf-bot z-10"
            shade="ul-shade-bot"
          />
          {/* the bottom leaf lands last, so it ends the flip */}
          <span
            key={`e${view.key}`}
            className="ul-flip-end absolute"
            onAnimationEnd={() => setView((v) => (v.key === view.key ? { ...v, flipping: false } : v))}
          />
        </>
      )}
    </span>
  );
}

function ClockCard({ label, value, tone, grow }) {
  return (
    <div className={grow ? "flex-[1.4]" : "flex-1"}>
      <div className={`relative overflow-hidden rounded-xl sm:rounded-2xl ${tone}`}>
        <div className="relative z-10 bg-inherit font-(family-name:--lp-font) text-2xl font-bold leading-none tabular-nums tracking-tight sm:text-5xl lg:text-[3.5rem]">
          {/* invisible copy gives the card its height; FlipValue fills it */}
          <div className="invisible grid place-items-center py-4 sm:py-8">{pad2(value)}</div>
          <FlipValue value={value} />
        </div>
        {/* hinge line, above the flipping leaves */}
        <span className="pointer-events-none absolute inset-x-0 top-1/2 z-20 h-px -translate-y-1/2 bg-black/40" aria-hidden="true" />
      </div>
      <p className="mt-2.5 text-center text-[9px] font-semibold uppercase tracking-[0.14em] text-white/50 max-sm:text-(--lp-muted) sm:mt-3 sm:text-[11px] sm:tracking-[0.18em]">{label}</p>
    </div>
  );
}

function Roadmap({ activeIdx, fraction }) {
  const nodes = [...PHASES.map((p) => ({ label: p.short, note: p.note })), { label: "Boards", note: "15 Feb" }];
  const fill = Math.min(1, (activeIdx + fraction) / (nodes.length - 1));

  return (
    <div className="relative">
      <div className="absolute left-[12.5%] right-[12.5%] top-3.5 h-0.5 -translate-y-1/2 rounded-full bg-white/10 max-sm:bg-(--lp-ink)/10" aria-hidden="true">
        <div
          className="h-full origin-left rounded-full bg-(--lp-yellow) transition-transform duration-1000 ease-out"
          style={{ transform: `scaleX(${fill})` }}
        />
      </div>
      <ol className="relative grid grid-cols-4">
        {nodes.map((n, i) => {
          const isBoards = i === nodes.length - 1;
          const done = i < activeIdx;
          const active = i === activeIdx;
          return (
            <li key={n.label} className="flex flex-col items-center text-center" aria-current={active ? "step" : undefined}>
              <span className="relative grid h-7 w-7 place-items-center">
                {/* static halo marks "you are here" (no pulsing) */}
                {active && <span className="absolute -inset-1.5 rounded-full bg-(--lp-yellow)/20" aria-hidden="true" />}
                <span
                  className={`relative grid h-7 w-7 place-items-center rounded-full ring-4 ring-(--lp-ink) max-sm:ring-(--lp-grey) ${
                    isBoards
                      ? "bg-white text-(--lp-ink) max-sm:bg-(--lp-ink) max-sm:text-white"
                      : done || active
                        ? "bg-(--lp-yellow) text-(--lp-ink)"
                        : "border border-white/20 bg-(--lp-ink-soft) text-white/35 max-sm:border-(--lp-ink)/20 max-sm:bg-white max-sm:text-(--lp-ink)/40"
                  }`}
                >
                  {isBoards ? <TargetIcon className="h-3.5 w-3.5" /> : done ? <CheckCircleIcon className="h-3.5 w-3.5" /> : <span className="h-1.5 w-1.5 rounded-full bg-current" />}
                </span>
              </span>
              <span className={`mt-3 text-xs font-semibold leading-tight sm:text-[13px] ${active ? "text-white max-sm:text-(--lp-ink)" : done ? "text-white/75 max-sm:text-(--lp-ink)" : "text-white/50 max-sm:text-(--lp-muted)"}`}>
                {n.label}
              </span>
              <span className={`mt-0.5 text-[10px] font-medium sm:text-xs ${active ? "text-(--lp-yellow) max-sm:text-(--lp-blue-deep)" : "text-white/40 max-sm:text-(--lp-muted)"}`}>{n.note}</span>
            </li>
          );
        })}
      </ol>
    </div>
  );
}


const FACE_TICKS = Array.from({ length: 60 }, (_, i) => i);

// Small alarm clock beside the headline, phones only. Live hands, gentle ring-wobble, static under reduced motion.
function MobileClock({ now }) {
  const date = new Date(now);
  const secAngle = Math.floor(now / 1000) * 6;
  const minAngle = date.getMinutes() * 6 + date.getSeconds() * 0.1;
  const hourAngle = (date.getHours() % 12) * 30 + date.getMinutes() * 0.5;
  const rot = (deg) => ({ transformOrigin: "60px 60px", transform: `rotate(${deg}deg)` });
  return (
    <div className="pointer-events-none absolute right-1 top-1/2 h-[88px] w-[88px] -translate-y-1/2 sm:hidden" aria-hidden="true">
      <style>{`
        @keyframes ul-m-wobble { 0%, 86%, 100% { transform: rotate(0deg); } 89% { transform: rotate(-6deg); } 92% { transform: rotate(6deg); } 95% { transform: rotate(-4deg); } 98% { transform: rotate(3deg); } }
        .ul-m-clock { animation: ul-m-wobble 6s ease-in-out infinite; transform-origin: 50% 85%; }
        .ul-m-sec { transition: transform 0.3s cubic-bezier(0.34, 1.7, 0.5, 1); }
        @media (prefers-reduced-motion: reduce) { .ul-m-clock { animation: none; } .ul-m-sec { transition: none; } }
      `}</style>
      <div className="ul-m-clock relative h-full w-full drop-shadow-[0_10px_12px_rgba(15,17,21,0.22)]">
        <span className="absolute left-[7px] top-[2px] h-3 w-6 -rotate-[26deg] rounded-t-full bg-(--lp-yellow) shadow-[inset_0_-3px_0_rgba(15,17,21,0.18)]" />
        <span className="absolute right-[7px] top-[2px] h-3 w-6 rotate-[26deg] rounded-t-full bg-(--lp-yellow) shadow-[inset_0_-3px_0_rgba(15,17,21,0.18)]" />
        <span className="absolute bottom-0 left-[16px] h-2.5 w-1.5 rotate-[22deg] rounded-b-full bg-(--lp-ink)" />
        <span className="absolute bottom-0 right-[16px] h-2.5 w-1.5 -rotate-[22deg] rounded-b-full bg-(--lp-ink)" />
        <svg className="relative block h-full w-full" viewBox="0 0 120 120">
          <circle cx="60" cy="60" r="58" fill="var(--lp-yellow)" />
          <circle cx="60" cy="60" r="50" fill="#fff" />
          {FACE_TICKS.filter((i) => i % 5 === 0).map((i) => (
            <line key={i} x1="60" x2="60" y1="13" y2="22" stroke="var(--lp-ink)" strokeWidth="3" strokeLinecap="round" transform={`rotate(${i * 6} 60 60)`} />
          ))}
          <g style={rot(hourAngle)}><rect x="58.2" y="32" width="3.6" height="30" rx="1.8" fill="var(--lp-ink)" /></g>
          <g style={rot(minAngle)}><rect x="58.6" y="21" width="2.8" height="41" rx="1.4" fill="var(--lp-ink)" /></g>
          <g className="ul-m-sec" style={rot(secAngle)}><rect x="59.2" y="19" width="1.6" height="52" rx="0.8" fill="var(--lp-blue-deep)" /></g>
          <circle cx="60" cy="60" r="4.6" fill="var(--lp-yellow)" stroke="var(--lp-ink)" strokeWidth="1.8" />
        </svg>
      </div>
    </div>
  );
}

export default function ExamCountdownBanner() {
  const navigate = useNavigate();
  const now = useNow();

  const remaining = Math.max(0, Math.floor((BOARD_EXAM_START - now) / 1000));
  const days = Math.floor(remaining / DAY);
  const weeks = Math.floor(days / 7);
  const clock = [
    { label: "Days", value: days },
    { label: "Hours", value: Math.floor((remaining % DAY) / 3600) },
    { label: "Minutes", value: Math.floor((remaining % 3600) / 60) },
    { label: "Seconds", value: remaining % 60 },
  ];

  // Which roadmap phase are we in, and how far through it?
  const idx = PHASES.findIndex((p) => now < p.end);
  const activeIdx = idx === -1 ? PHASES.length : idx;
  const phaseStart = activeIdx === 0 ? ROADMAP_START : PHASES[activeIdx - 1]?.end;
  const phaseEnd = PHASES[activeIdx]?.end;
  const fraction = phaseEnd ? Math.min(1, Math.max(0, (now - phaseStart) / (phaseEnd - phaseStart))) : 0;
  const phase = PHASES[activeIdx];

  // One calm tile colour; only the days figure carries the accent.
  const tile = "bg-(--lp-ink-soft) text-white ring-1 ring-white/10";
  const accentTile = "bg-(--lp-ink-soft) text-(--lp-yellow) ring-1 ring-white/10";
  const tones = [accentTile, tile, tile, tile];

  return (
    <section className="py-8 md:py-14" aria-labelledby="exam-countdown-title">
      <style>{`
        .ul-leaf-top { transform-origin: 50% 100%; backface-visibility: hidden; animation: ul-leaf-top 0.3s cubic-bezier(0.55, 0, 1, 0.8) both; }
        .ul-leaf-bot { transform-origin: 50% 0%; backface-visibility: hidden; transform: rotateX(90deg); animation: ul-leaf-bot 0.36s cubic-bezier(0.1, 0.8, 0.3, 1) 0.28s both; }
        .ul-shade-top { opacity: 0; animation: ul-shade-top 0.3s linear both; }
        .ul-shade-bot { opacity: 0.4; animation: ul-shade-bot 0.36s ease-out 0.28s both; }
        .ul-flip-end { width: 0; height: 0; animation: ul-flip-end 0.64s linear both; }
        @keyframes ul-leaf-top { from { transform: rotateX(0deg); } to { transform: rotateX(-90deg); } }
        @keyframes ul-leaf-bot { from { transform: rotateX(90deg); } to { transform: rotateX(0deg); } }
        @keyframes ul-shade-top { from { opacity: 0; } to { opacity: 0.45; } }
        @keyframes ul-shade-bot { from { opacity: 0.4; } to { opacity: 0; } }
        @keyframes ul-flip-end { from { opacity: 1; } to { opacity: 0.99; } }
      `}</style>

      <div className={SHELL}>
        <Reveal className="relative">
          <div className="relative overflow-hidden rounded-[28px] bg-(--lp-ink) px-5 py-8 text-white max-sm:bg-transparent max-sm:px-0 max-sm:py-2 max-sm:text-(--lp-ink) sm:rounded-[32px] sm:px-12 sm:py-14 sm:shadow-[0_32px_64px_-32px_rgba(15,17,21,0.5)]">
            {/* quiet atmosphere: two soft glows and a hairline highlight along the top edge */}
            <div className="pointer-events-none absolute inset-0 max-sm:hidden" aria-hidden="true">
              <div className="absolute -left-28 -top-28 h-80 w-80 rounded-full bg-(--lp-yellow)/[0.07] blur-3xl" />
              <div className="absolute -bottom-36 -right-28 h-[26rem] w-[26rem] rounded-full bg-(--lp-blue)/25 blur-3xl" />
              <div className="absolute inset-x-12 top-0 h-px bg-linear-to-r from-transparent via-white/30 to-transparent" />
            </div>

            <div className="relative grid items-center gap-8 sm:gap-10 lg:grid-cols-[1fr_auto_1.15fr] lg:gap-14">
              {/* ───────── left: the message ───────── */}
              <div>
                <span className="inline-flex items-center gap-2 rounded-full bg-white/[0.06] px-3.5 py-1.5 text-[10px] font-semibold uppercase tracking-[0.16em] text-white/85 ring-1 ring-inset ring-white/15 max-sm:bg-(--lp-yellow) max-sm:text-(--lp-ink) max-sm:ring-0 sm:text-[11px]">
                  <ClockIcon className="h-3.5 w-3.5 text-(--lp-yellow) max-sm:text-(--lp-ink)" />
                  Board exams are coming up
                </span>

                <div className="relative">
                  <h2 id="exam-countdown-title" className="mt-5 max-w-md text-balance font-(family-name:--lp-font) text-[1.75rem] font-bold leading-[1.08] tracking-tight max-sm:pr-24 sm:text-[2.75rem]">
                    Boards are <span className="text-(--lp-yellow) max-sm:text-(--lp-ink)">{days} days</span> away.
                    <span className="mt-1 block text-white/55 max-sm:text-(--lp-ink)">Practise like it.</span>
                  </h2>
                  <MobileClock now={now} />
                </div>

                <p className="mt-4 max-w-sm text-base leading-7 text-white/65 max-sm:hidden">
                  Get exam ready with focused test series practice — every test you take now is one less surprise on exam day.
                </p>

                <ul className="mt-6 space-y-2.5 max-sm:hidden">
                  {["Chapter-wise tests", "Full-length mocks", "Per-question reports"].map((perk) => (
                    <li key={perk} className="flex items-center gap-2.5 text-sm font-medium text-white/80">
                      <CheckCircleIcon className="h-4 w-4 shrink-0 text-(--lp-yellow)" />
                      {perk}
                    </li>
                  ))}
                </ul>

                <div className="mt-8 max-sm:hidden">
                  <PillButton tone="yellow" className="w-full sm:w-auto [&>span:first-child]:flex-1 [&>span:first-child]:text-center sm:[&>span:first-child]:flex-none" onClick={() => navigate("/test-series")}>
                    Start practising today
                  </PillButton>
                </div>
              </div>

              {/* hairline divider */}
              <div className="hidden h-full min-h-[240px] w-px bg-linear-to-b from-transparent via-white/15 to-transparent lg:block" aria-hidden="true" />

              {/* ───────── right: the clock + roadmap ───────── */}
              <div>
                <p className="sr-only">
                  {days} days until the expected start of the CBSE board exam season on 15 February 2027.
                </p>

                {phase && (
                  <p className="mb-4 inline-flex items-center gap-2.5 text-xs font-medium text-white/65 max-sm:rounded-full max-sm:bg-(--lp-grey) max-sm:px-3 max-sm:py-1.5 max-sm:text-(--lp-ink)/80 max-sm:ring-1 max-sm:ring-(--lp-line)">
                    <span className="h-1.5 w-1.5 rounded-full bg-(--lp-yellow) shadow-[0_0_0_4px_rgba(255,216,77,0.18)]" aria-hidden="true" />
                    <span>
                      {weeks} weeks to go · Right now: <span className="font-semibold text-white max-sm:text-(--lp-blue-deep)">{phase.label}</span>
                    </span>
                  </p>
                )}

                <div className="flex items-start gap-2.5 sm:gap-3" role="img" aria-label={`${days} days, ${clock[1].value} hours, ${clock[2].value} minutes left`}>
                  {clock.map((c, i) => (
                    <ClockCard key={c.label} label={c.label} value={c.value} tone={tones[i]} grow={i === 0} />
                  ))}
                </div>

                <div className="mt-7 rounded-2xl bg-white/[0.03] px-3 pb-5 pt-4 ring-1 ring-white/10 max-sm:bg-(--lp-grey) max-sm:ring-(--lp-line) sm:mt-8 sm:px-6 sm:pt-5">
                  <p className="mb-4 px-1 text-[10px] font-semibold uppercase tracking-[0.18em] text-white/45 max-sm:text-(--lp-muted) sm:text-[11px]">Your prep roadmap</p>
                  <Roadmap activeIdx={activeIdx} fraction={fraction} />
                </div>

                <p className="mt-4 text-[11px] leading-4 text-white/45 max-sm:text-(--lp-muted) sm:text-xs sm:leading-5">Expected CBSE exam season start: 15 Feb 2027; official dates may change. Roadmap is a suggested plan.</p>
              </div>
            </div>
          </div>
        </Reveal>
      </div>
    </section>
  );
}
