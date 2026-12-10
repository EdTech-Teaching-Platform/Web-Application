import { useCallback, useEffect, useState } from "react";
import { discountsApi } from "../../services/discountsApi";
import { useRpc } from "../../hooks/useRpc";
import { PageHeader, Pager, RowMenu, StatusBadge, fmtDate, inr, takeFlash, useActor, useDiscountNavigate, useToast } from "./DiscountsShared";

const SIZE = 8;
const ACTION_DONE = { activate: "activated", deactivate: "deactivated", archive: "archived", restore: "restored (inactive)" };

export default function ManageDiscounts() {
  const navigate = useDiscountNavigate();
  const actor = useActor();
  const [search, setSearch] = useState("");
  const [status, setStatus] = useState("all");
  const [page, setPage] = useState(1);
  const [busy, setBusy] = useState(null);
  const [, setToast, toastEl] = useToast();
  const [debouncedSearch, setDebouncedSearch] = useState("");
  // A new search (after its debounce) or status goes back to page 1.
  useEffect(() => { const t = setTimeout(() => { setDebouncedSearch(search.trim()); setPage(1); }, 300); return () => clearTimeout(t); }, [search]);
  // A message left by the create / edit form (it navigates back here).
  useEffect(() => { const m = takeFlash(); if (m) setToast({ message: m, tone: "success" }); }, [setToast]);
  // QA triage P8 item 1 (#2, the admin freeze): this was an inline arrow, so
  // every render made a new request, useRpc refetched, the response rendered
  // again, and the page sent requests without end. Leaving the page then
  // queued the next page behind them and the portal looked frozen. Stable now:
  // useRpc refetches by itself only when the search, status or page changes.
  const request = useCallback(() => discountsApi.list({ search: debouncedSearch, status, page, size: SIZE }), [debouncedSearch, status, page]);
  const result = useRpc(request);
  const stats = useRpc(discountsApi.stats);
  const rows = result.data?.rows || [];
  const total = result.data?.total || 0;

  const act = async (r, action) => {
    setBusy(r.id);
    try {
      await discountsApi.status(r.id, action);
      setToast({ message: `"${r.name}" ${ACTION_DONE[action]}.`, tone: "success" });
      result.refetch().catch(() => {});
      stats.refetch().catch(() => {});
    } catch (e) {
      setToast({ message: `Couldn't update "${r.name}": ${e.message}`, tone: "error" });
    } finally {
      setBusy(null);
    }
  };

  const menu = (r) => {
    if (!actor.can("edit")) return [];
    const s = r.stored_status;
    return [
      s !== "archived" && { label: "Edit", onClick: () => navigate(`/admin/discounts/edit/${r.id}`) },
      s === "inactive" && r.display_status !== "expired" && { label: "Activate", onClick: () => act(r, "activate") },
      s === "active" && { label: "Deactivate", onClick: () => act(r, "deactivate") },
      s !== "archived" && { label: "Archive", danger: true, onClick: () => act(r, "archive") },
      s === "archived" && { label: "Restore", onClick: () => act(r, "restore") },
    ];
  };

  return <div>
    {toastEl}
    <PageHeader title="Manage Discounts" subtitle="Create, activate and monitor platform offers." />
    <div className="ul-edu-toolbar ul-dsc-filters"><input placeholder="Search by name or code…" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search discounts" /><select value={status} onChange={(e) => { setStatus(e.target.value); setPage(1); }} aria-label="Status"><option value="all">All statuses</option>{[["active", "Active"], ["scheduled", "Scheduled"], ["expired", "Expired"], ["inactive", "Inactive"], ["archived", "Archived"]].map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></div>
    <div className="ul-stats">
      <div className="ul-stat-card">Total <strong>{stats.data?.total ?? "—"}</strong></div>
      <div className="ul-stat-card">Active <strong>{stats.data?.active ?? "—"}</strong></div>
      <div className="ul-stat-card">Redemptions <strong>{stats.data?.total_redemptions ?? "—"}</strong></div>
      <div className="ul-stat-card">Discount given <strong>{stats.data ? inr(stats.data.total_discount_given_inr) : "—"}</strong></div>
    </div>
    <div className="ul-card ul-edu-table-card">{result.loading ? <div className="ul-edu-empty">Loading discounts…</div>
      : result.error ? <div className="ul-edu-empty">Couldn't load discounts. {result.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>
      : !rows.length ? <div className="ul-edu-empty">{debouncedSearch || status !== "all" ? "No discounts match these filters." : "No discounts yet. Create one to offer students a coupon."}</div>
      : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Name</th><th>Coupon</th><th>Offer</th><th>Applies to</th><th>Status</th><th>Used</th><th>Expires</th><th /></tr></thead><tbody>{rows.map((r) => (
        <tr key={r.id} aria-busy={busy === r.id || undefined}>
          <td>{r.name}<span className="ul-dsc-sub">{r.code}</span></td>
          <td><span className="ul-dov-code">{r.coupon_code}</span></td>
          <td>{r.value_label} off{r.max_discount_inr != null && <span className="ul-dsc-sub">up to {inr(r.max_discount_inr)}</span>}</td>
          <td>{r.applies_to || "—"}</td>
          <td><StatusBadge status={r.display_status} /></td>
          <td>{r.used_count ?? 0}{r.usage_limit != null ? ` / ${r.usage_limit}` : ""}{Number(r.reserved_count) > 0 && <span className="ul-dsc-sub">{r.reserved_count} in checkout</span>}</td>
          <td>{r.expires_at ? fmtDate(r.expires_at) : "Never"}</td>
          <td>{busy === r.id ? <span className="ul-dsc-sub">Saving…</span> : <RowMenu items={menu(r)} />}</td>
        </tr>))}</tbody></table></div>}
      <Pager page={page} setPage={setPage} total={total} size={SIZE} />
    </div>
  </div>;
}
