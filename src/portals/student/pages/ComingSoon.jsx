// Guard for student screens that have no backend yet (messages, bookings,
// certificates, notifications, …). Shows an honest "coming soon" instead of
// the old mock data. The list lives in docs/ADMIN_BACKEND_TODO.md.
import { useNavigate } from "react-router-dom";
import Button from "../../../components/ui/Button";
import { ClockIcon } from "../../../components/ui/icons";
import { EmptyPanel } from "../components/PageState";
import { Rise } from "../components/StudentKit";

const WIDE = "mx-auto w-full max-w-7xl space-y-6 px-4 py-4 pb-12 sm:space-y-8 sm:px-6 sm:py-6 lg:px-8";
const SURFACE = "rounded-2xl bg-white ring-1 ring-(--lp-line) shadow-[0_1px_2px_rgb(15_17_21/0.04)]";

export default function ComingSoon({ title = "This page" }) {
  const navigate = useNavigate();
  return (
    <div className={WIDE}>
      <Rise>
        <header className={`${SURFACE} p-5 sm:p-8`}>
          <p className="text-xs font-semibold uppercase tracking-[0.14em] text-(--lp-muted)">Coming soon</p>
          <h1 className="mt-2 font-display text-[1.75rem] font-semibold leading-tight tracking-tight text-(--lp-ink) sm:text-[2.25rem]">{title}</h1>
        </header>
      </Rise>
      <EmptyPanel
        icon={ClockIcon}
        heading={`${title} is coming soon`}
        message="We're still building this part of Universal Learning. Test series, reports and your history are ready now."
        action={<Button fullWidth={false} onClick={() => navigate("/student/dashboard")}>Go to dashboard</Button>}
      />
    </div>
  );
}
