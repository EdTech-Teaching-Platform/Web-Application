// Landing "Meet the founders" section: a compact team strip. Six portrait
// cards sit in one row (three per row on phones); choosing one opens that
// founder's story (bio, focus, highlights, profile link) in a single panel below,
// so six people take roughly the height of one card. Arrow keys move between
// founders. Same electric blue / ink / yellow system as the rest of the page.
//
// All names, titles, bios, quotes and numbers below are PLACEHOLDER copy
// (dummy founders). Portraits are generic placeholder headshots from
// Unsplash; if one fails to load it is hidden and the initials monogram
// underneath shows instead. Swap FOUNDERS / HIGHLIGHTS for the
// real team and real photos before launch. Purely presentational: no routes,
// auth or data.
import { Fragment, useRef, useState } from "react";
import { LinkedInIcon } from "../../../components/ui/icons";
import { Reveal, SectionHead, Squiggle } from "./LandingUI";

const SHELL = "mx-auto w-full max-w-[1200px] px-5 sm:px-8";

// Placeholder portraits (Unsplash, face-cropped). Distinct from the photos the
// educators section uses, so no face repeats on the page.
const portrait = (id) => `https://images.unsplash.com/photo-${id}?auto=format&fit=crop&crop=faces&w=480&h=560&q=70`;

const FOUNDERS = [
  {
    id: "f1",
    name: "Salim",
    role: "Founder",
    focus: "Vision & strategy",
    photo: portrait("1472099645785-5658abf4ff4e"),
    bio: "Former IIT Delhi topper who coached board and JEE students for six years before building the product he wished he had.",
    quote: "A score is only useful if it tells you what to do next.",
  },
  {
    id: "f3",
    name: "Anuragi Raman",
    role: "Mentor",
    subtitle: "Co-founder & CEO, CollegeDoors",
    focus: "Education",
    tileLabel: "Mentor",   // shown under his name on the portrait card instead of the focus
    photo: "/founders/anuragi-raman.jpg",
    linkedin: "https://www.linkedin.com/in/anuragiraman/",
    // Real details from his founder form. `marks` are phrases of the bio shown in bold.
    bio: "Anuragi is actively mentoring the team at Universal Learning. Anuragi is co-founder & CEO of CollegeDoors. He brings decades of experience in Ed Tech and Education system management. He is an alum of IIT Kharagpur and IIM Ahmedabad and total 30 years’ experience comprising of leadership stints corporates and entrepreneurship.",
    marks: ["actively mentoring the team at Universal Learning", "co-founder & CEO of CollegeDoors", "decades of experience in Ed Tech and Education system management", "IIT Kharagpur and IIM Ahmedabad", "30 years’ experience"],
    quote: "Education is behind progress of any society. To educate more, it is mandatory to enable educators to build success stories.",
    facts: [
      { value: "30 years", label: "Total experience", tone: "ink" },
      { value: "IIT Kharagpur", label: "Studied at", tone: "blue" },
      { value: "IIM Ahmedabad", label: "Studied at", tone: "blue" },
    ],
    expertiseLabel: "Experience in",
    expertise: ["Ed Tech", "Education system management", "Corporate leadership", "Entrepreneurship"],
  },
  {
    id: "f2",
    name: "Deepak Gupta",
    role: "Co-Founder – Universal Learning Platform",
    subtitle: "Mathematics educator & academic coordinator",
    focus: "Educational Platform Development",
    tileLabel: "Co-Founder",   // shown under his name on the portrait card
    photo: "/founders/deepak-gupta.jpg",
    // Real details from his founder form. `marks` are phrases of the bio shown in bold.
    bio: "Deepak Gupta is a seasoned Mathematics educator and academic coordinator with 20 years of teaching experience across Class 11, Class 12, and competitive curricula. As Co-Lead at Universal Learning Platform (ULP), he specializes in structured test-series design, conceptual problem-solving, and academic mentoring.",
    marks: ["Mathematics educator and academic coordinator", "20 years of teaching experience", "Class 11, Class 12, and competitive curricula", "Co-Lead at Universal Learning Platform (ULP)"],
    quote: "Empowering every learner through accessible education, innovation, and limitless opportunities.",
    facts: [
      { value: "20 years", label: "Teaching experience", tone: "ink" },
      { value: "Class 11 & 12", label: "Plus competitive curricula" },
      { value: "Mathematics", label: "Core subject" },
    ],
    expertise: ["Structured test-series design", "Conceptual problem-solving", "Academic mentoring"],
  },
  {
    id: "f4",
    name: "Muhammad Ahmad",
    role: "Founder",
    focus: "Operations & community",
    photo: portrait("1492562080023-ab3db95bfbce"),
    bio: "Built operations at two consumer start-ups. Owns educator onboarding, student support and school partnerships.",
    quote: "Students remember how quickly we helped, not how well we planned.",
  },
  {
    id: "f5",
    name: "Rehan",
    role: "Founder",
    focus: "Learning science & data",
    photo: portrait("1494790108377-be9c29b29330"),
    bio: "Data scientist who turned thousands of mock-test attempts into the topic-level reports students use to decide what to revise.",
    quote: "Measure what a student can do, not how long they sat.",
  },
  {
    id: "f6",
    name: "Ananya Iyer",
    role: "Founder",
    focus: "Growth & partnerships",
    photo: portrait("1438761681033-6461ffad8d80"),
    bio: "Former school-programme lead who brings coaching centres and schools onto the platform and listens to what their students need.",
    quote: "The best growth plan is a student telling a friend.",
  },
];

const HIGHLIGHTS = [
  { value: "90+", label: "years of combined experience" },
  { value: "6", label: "founders, 1 shared mission" },
  { value: "2018", label: "where it all began" },
];

const initialsOf = (name = "") =>
  name.replace(/^Dr\.?\s+/i, "").split(/\s+/).filter(Boolean).slice(0, 2).map((w) => w[0]).join("").toUpperCase();

// Bold the given phrases inside a bio (plain string split, no HTML).
function Highlighted({ text, marks = [] }) {
  if (!marks.length) return text;
  const escaped = marks.map((m) => m.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  const parts = text.split(new RegExp(`(${escaped.join("|")})`, "g"));
  return parts.map((part, i) => (marks.includes(part)
    ? <strong key={i} className="font-medium text-(--lp-ink)">{part}</strong>
    : <Fragment key={i}>{part}</Fragment>));
}

function FounderTab({ founder, selected, onSelect, index, onKey, tabRef }) {
  return (
    <button
      ref={tabRef}
      type="button"
      role="tab"
      id={`founder-tab-${founder.id}`}
      aria-selected={selected}
      aria-controls="founder-panel"
      tabIndex={selected ? 0 : -1}
      onClick={() => onSelect(index)}
      onKeyDown={onKey}
      className="group flex h-full w-full min-w-0 flex-col items-stretch text-left outline-none"
    >
      {/* Clean portrait card: the photo fills the frame (no arch, rings or colour
          block), so every photo sits the same way whatever its own background. */}
      <span
        className={`relative block aspect-[4/5] w-full lg:aspect-square overflow-hidden rounded-2xl bg-(--lp-grey) transition-[transform,box-shadow] duration-300 ease-out group-hover:-translate-y-1 group-focus-visible:ring-2 group-focus-visible:ring-(--lp-blue-deep) group-focus-visible:ring-offset-2 ${selected ? "-translate-y-1 shadow-[0_18px_34px_-16px_rgb(15_17_21/0.5)] ring-2 ring-(--lp-ink) ring-offset-2" : "shadow-[0_8px_20px_-14px_rgb(15_17_21/0.4)] ring-1 ring-(--lp-line)"}`}
      >
        <span className="absolute inset-0 grid place-items-center bg-(--lp-ink) font-(family-name:--lp-font) text-3xl font-bold text-(--lp-yellow)" aria-hidden="true">
          {initialsOf(founder.name)}
        </span>
        <img
          src={founder.photo}
          alt={`${founder.name}, ${founder.role}`}
          loading="lazy"
          draggable="false"
          onError={(e) => { e.currentTarget.style.display = "none"; }}
          className="absolute inset-0 h-full w-full object-cover object-[50%_18%] transition-transform duration-500 ease-out group-hover:scale-[1.04]"
        />
        <span className="absolute inset-x-0 bottom-0 h-1/4 bg-linear-to-t from-black/20 to-transparent" aria-hidden="true" />
      </span>
      <span className={`mt-3 block h-5 truncate font-(family-name:--lp-font) text-sm font-bold tracking-tight sm:text-[15px] ${selected ? "text-(--lp-ink)" : "text-(--lp-ink)/80"}`}>{founder.name}</span>
      <span className="mt-0.5 line-clamp-2 min-h-[2.2em] text-[11px] font-semibold uppercase leading-[1.1] tracking-[0.08em] text-(--lp-muted)">{founder.tileLabel || founder.focus}</span>
      <span className={`mt-2 block h-[3px] rounded-full bg-(--lp-blue) transition-[transform,opacity] duration-300 ease-out ${selected ? "scale-x-100 opacity-100" : "scale-x-0 opacity-0"}`} aria-hidden="true" />
    </button>
  );
}

function FounderShowcase() {
  const [active, setActive] = useState(0);
  const tabs = useRef([]);
  const founder = FOUNDERS[active];

  const select = (i) => {
    const next = (i + FOUNDERS.length) % FOUNDERS.length;
    setActive(next);
    tabs.current[next]?.focus();
  };
  const onKey = (e) => {
    if (e.key === "ArrowRight" || e.key === "ArrowDown") { e.preventDefault(); select(active + 1); }
    else if (e.key === "ArrowLeft" || e.key === "ArrowUp") { e.preventDefault(); select(active - 1); }
    else if (e.key === "Home") { e.preventDefault(); select(0); }
    else if (e.key === "End") { e.preventDefault(); select(FOUNDERS.length - 1); }
  };

  return (
    <div className="mt-10 md:mt-12">
      <div role="tablist" aria-label="Founders" className="grid grid-cols-3 gap-x-3 gap-y-6 sm:grid-cols-6 sm:gap-x-4">
        {FOUNDERS.map((f, i) => (
          <Reveal key={f.id} delay={i * 60} className="h-full">
            <FounderTab founder={f} index={i} selected={i === active} onSelect={setActive} onKey={onKey} tabRef={(el) => { tabs.current[i] = el; }} />
          </Reveal>
        ))}
      </div>

      <div
        key={founder.id}
        role="tabpanel"
        id="founder-panel"
        aria-labelledby={`founder-tab-${founder.id}`}
        className="mt-6 overflow-hidden rounded-[1.75rem] bg-white shadow-[0_1px_2px_rgb(15_17_21/0.04),0_18px_40px_-20px_rgb(15_17_21/0.25)] ring-1 ring-(--lp-line)"
      >
        <span className="block h-1.5 w-full bg-(--lp-blue)" aria-hidden="true" />
        <div className="p-5 sm:p-6 lg:px-9 lg:py-8">
          <div className="flex items-start justify-between gap-4">
            <div className="min-w-0">
              <h3 className="font-(family-name:--lp-font) text-2xl font-bold leading-tight tracking-tight text-(--lp-ink) sm:text-3xl">{founder.name}</h3>
              <p className="mt-1.5 text-[15px] font-semibold text-(--lp-blue-deep)">{founder.role}</p>
              {founder.subtitle && <p className="mt-0.5 text-sm text-(--lp-muted)">{founder.subtitle}</p>}
            </div>
            <div className="flex shrink-0 items-center gap-3 text-(--lp-ink)">
              {/* Profile links are placeholders: static marks until real URLs exist. */}
              <span aria-hidden={founder.linkedin ? undefined : "true"}>
                {founder.linkedin ? (
                  <a href={founder.linkedin} target="_blank" rel="noopener noreferrer" aria-label={`${founder.name} on LinkedIn`}
                    className="pointer-events-auto grid h-10 w-10 place-items-center rounded-full bg-(--lp-grey) transition-colors duration-200 hover:bg-(--lp-ink) hover:text-white focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-(--lp-blue-deep)">
                    <LinkedInIcon width={17} height={17} />
                  </a>
                ) : (
                  <span className="grid h-10 w-10 place-items-center rounded-full bg-(--lp-grey)"><LinkedInIcon width={17} height={17} /></span>
                )}
              </span>
            </div>
          </div>

          {founder.facts && (
            <dl className="mt-6 grid grid-cols-3 divide-x divide-(--lp-line) border-y border-(--lp-line)" aria-label={`${founder.name} at a glance`}>
              {founder.facts.map((f, i) => (
                <div key={f.label + f.value} className="px-4 py-4 first:pl-0 sm:px-8 sm:first:pl-0">
                  <dd className={`font-(family-name:--lp-font) text-lg font-bold leading-tight tracking-tight sm:text-xl ${i === 0 ? "text-(--lp-blue-deep)" : "text-(--lp-ink)"}`}>{f.value}</dd>
                  <dt className="mt-0.5 text-xs leading-snug text-(--lp-muted)">{f.label}</dt>
                </div>
              ))}
            </dl>
          )}

          <p className={`${founder.facts ? "mt-6" : "mt-6 border-t border-(--lp-line) pt-6"} text-[15px] leading-7 text-(--lp-muted)`}><Highlighted text={founder.bio} marks={founder.marks} /></p>

          {founder.expertise && (
            <div className="mt-6 flex flex-wrap items-center gap-x-4 gap-y-2">
              <h4 className="text-[11px] font-bold uppercase tracking-[0.14em] text-(--lp-muted)">{founder.expertiseLabel || "Expertise"}</h4>
              <ul className="flex flex-wrap gap-2">
                {founder.expertise.map((x) => (
                  <li key={x} className="rounded-md bg-(--lp-grey) px-3 py-1.5 text-[13px] text-(--lp-ink)">{x}</li>
                ))}
              </ul>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}

export default function FoundersSection() {
  return (
    <section id="founders" className="relative scroll-mt-24 overflow-x-clip bg-white py-16 md:py-24" aria-labelledby="founders-title">
      {/* soft backdrop shapes */}
      <div className="pointer-events-none absolute inset-0" aria-hidden="true">
        <div className="absolute -right-32 top-10 h-[420px] w-[420px] rounded-full bg-(--lp-blue-tint)" />
        <div className="absolute -left-24 bottom-40 h-72 w-72 rounded-full bg-(--lp-yellow-soft)/70" />
        <div
          className="absolute inset-0 opacity-70"
          style={{
            backgroundImage: "radial-gradient(rgb(15 17 21 / 0.07) 1px, transparent 1.2px)",
            backgroundSize: "28px 28px",
            maskImage: "radial-gradient(ellipse at 50% 20%, black 0%, transparent 65%)",
            WebkitMaskImage: "radial-gradient(ellipse at 50% 20%, black 0%, transparent 65%)",
          }}
        />
      </div>

      <div className={`${SHELL} relative`}>
        <Reveal className="grid items-end gap-8 lg:grid-cols-[1.25fr_0.75fr] lg:gap-16">
          <div>
            <SectionHead
              align="left"
              maxW="max-w-2xl"
              eyebrow="Meet the founders"
              title={<span id="founders-title">Built by teachers and engineers who{" "}<span className="relative inline-block text-(--lp-blue)">sat the exams.<Squiggle className="absolute -bottom-2 left-0 h-2.5 w-full text-(--lp-yellow)" /></span></span>}
            />
            <p className="mt-5 max-w-xl text-base leading-relaxed text-(--lp-muted)">
              We started Universal Learning because good practice and honest feedback shouldn't depend on which city you live in. Six founders, one shared obsession: help every student know exactly what to fix next.
            </p>
          </div>
          <dl className="grid grid-cols-3 gap-2.5 sm:gap-3">
            {HIGHLIGHTS.map((h, i) => (
              <div
                key={h.label}
                className={`rounded-2xl p-3.5 sm:rounded-3xl sm:p-4 ${i === 0 ? "bg-(--lp-ink) text-white" : i === 1 ? "bg-(--lp-yellow) text-(--lp-ink)" : "bg-(--lp-blue) text-white"}`}
              >
                <dd className="font-(family-name:--lp-font) text-2xl font-bold leading-none tracking-tight sm:text-3xl">{h.value}</dd>
                <dt className="mt-2 text-[11px] font-medium leading-snug opacity-80 sm:text-xs">{h.label}</dt>
              </div>
            ))}
          </dl>
        </Reveal>

        <FounderShowcase />
      </div>
    </section>
  );
}
