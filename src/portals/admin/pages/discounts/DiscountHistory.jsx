// Discount History — read-only timeline of admin actions on discounts and of
// coupon uses (list_discount_history, 20261206090300). Newest first, paged on
// the server.
import { useCallback, useEffect, useMemo, useState } from "react";
import { IconSearch } from "../../components/icons";
import { useRpc } from "../../hooks/useRpc";
import { discountsApi } from "../../services/discountsApi";
import { PageHeader, Pager, fmtDateTime, exportCsv, useToast } from "./DiscountsShared";
import { DISCOUNT_EVENTS as EVENTS, describeEvent } from "./discountForm";

const SIZE = 12;
export default function DiscountHistory() {
  const [q, setQ] = useState(""); const [search, setSearch] = useState("");
  const [eventType, setEventType] = useState("all"); const [discountId, setDiscountId] = useState("all");
  const [from, setFrom] = useState(""); const [to, setTo] = useState(""); const [page, setPage] = useState(1);
  const [exporting, setExporting] = useState(false);
  const [, setToast, toastEl] = useToast();
  // Every filter change goes back to page 1 (the search after its debounce).
  useEffect(() => { const t = setTimeout(() => { setSearch(q.trim()); setPage(1); }, 300); return () => clearTimeout(t); }, [q]);
  const pick = (setter) => (e) => { setter(e.target.value); setPage(1); };

  const filters = useMemo(() => ({ search, eventType: eventType === "all" ? null : eventType, discountId: discountId === "all" ? null : discountId, from: from || null, to: to || null }),
    [search, eventType, discountId, from, to]);
  const result = useRpc(useCallback(() => discountsApi.history({ ...filters, page, size: SIZE }), [filters, page]));
  const discounts = useRpc(useCallback(() => discountsApi.list({ size: 100, sort: "name_asc" }), []));
  const rows = result.data?.rows || []; const total = result.data?.total || 0;

  const exportAll = async () => {
    setExporting(true);
    try {
      const all = [];
      for (let p = 1; p <= 50; p += 1) {
        const r = await discountsApi.history({ ...filters, page: p, size: 100 });
        all.push(...r.rows);
        if (all.length >= r.total || !r.rows.length) break;
      }
      exportCsv("discount-history.csv", [["When", "Event", "Discount", "Coupon", "Done by", "Details"],
        ...all.map((e) => [fmtDateTime(e.occurred_at), EVENTS[e.event_type] || e.event_type, e.discount_name, e.coupon_code, e.actor_name || e.student_name || "", describeEvent(e)])]);
      discountsApi.logExport("discount-history", filters, all.length).catch(() => {});
      setToast({ message: `Exported ${all.length} history entr${all.length === 1 ? "y" : "ies"}.`, tone: "success" });
    } catch (e) {
      setToast({ message: `Couldn't export the history: ${e.message}`, tone: "error" });
    } finally {
      setExporting(false);
    }
  };

  return (
    <div>
      {toastEl}
      <PageHeader title="Discount History" subtitle="Every create, edit, status change and coupon use — newest first. This log is read-only.">
        <button type="button" className="ul-btn ul-btn--ghost" disabled={!total || exporting} onClick={exportAll}>{exporting ? "Exporting…" : "Export CSV"}</button>
      </PageHeader>
      <div className="ul-edu-toolbar ul-dsc-filters">
        <label className="ul-edu-search"><IconSearch size={14} color="var(--color-text-muted)" /><input type="text" placeholder="Search discounts, coupons or people…" value={q} onChange={(e) => setQ(e.target.value)} /></label>
        <select className="ul-edu-select" value={eventType} onChange={pick(setEventType)} aria-label="Event"><option value="all">Event: All</option>{Object.entries(EVENTS).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select>
        <select className="ul-edu-select" value={discountId} onChange={pick(setDiscountId)} aria-label="Discount"><option value="all">Discount: All</option>{(discounts.data?.rows || []).map((d) => <option key={d.id} value={d.id}>{d.name} ({d.coupon_code})</option>)}</select>
        <label className="ul-dsc-date"><span>From</span><input type="date" value={from} max={to || undefined} onChange={pick(setFrom)} /></label>
        <label className="ul-dsc-date"><span>To</span><input type="date" value={to} min={from || undefined} onChange={pick(setTo)} /></label>
      </div>
      <div className="ul-card ul-edu-table-card">
        {result.loading ? <div className="ul-edu-empty">Loading history…</div>
          : result.error ? <div className="ul-edu-empty">Couldn't load the history. {result.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>
          : rows.length === 0 ? <div className="ul-edu-empty">No activity matches these filters.</div> : (
            <div className="ul-edu-table-scroll ul-dsc-scroll">
              <table className="ul-edu-table ul-dsc-table" style={{ minWidth: 860 }}>
                <thead><tr><th>When</th><th>Event</th><th>Discount</th><th>Done by</th><th>Details</th></tr></thead>
                <tbody>{rows.map((e) => (
                  <tr key={`${e.event_type}:${e.id}`}>
                    <td style={{ whiteSpace: "nowrap" }}>{fmtDateTime(e.occurred_at)}</td>
                    <td><span className="ul-rh-strong">{EVENTS[e.event_type] || e.event_type}</span></td>
                    <td>{e.discount_name || "—"}<span className="ul-dsc-sub">{e.coupon_code}</span></td>
                    <td>{e.actor_name || e.student_name || "—"}<span className="ul-dsc-sub">{e.actor_name ? "Admin" : "Student"}</span></td>
                    <td style={{ maxWidth: 360 }}>{describeEvent(e)}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        <Pager page={page} setPage={setPage} total={total} size={SIZE} />
      </div>
    </div>
  );
}
