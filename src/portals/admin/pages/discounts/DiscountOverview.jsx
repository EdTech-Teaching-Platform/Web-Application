// Discount Management — Overview ("Performance summary"). Every figure comes
// from get_discount_analytics (20261206090300): redeemed coupon uses of paid
// orders in the chosen window, and the window before it for the deltas.
import { useCallback, useMemo, useState } from "react";
import { useRpc } from "../../hooks/useRpc";
import { discountsApi } from "../../services/discountsApi";
import { LineChart, dayRange, inr } from "./DiscountsShared";
import { IconPercent, IconWallet, IconUsers, IconChart, IconStar } from "../../components/icons";

const RANGES = [{ v: 7, l: "Last 7 days" }, { v: 14, l: "Last 14 days" }, { v: 30, l: "Last 30 days" }];

function Spark({ values, tone = "red" }) {
  const W = 96, H = 38, max = Math.max(1, ...values);
  const pts = values.map((v, i) => [values.length > 1 ? (i / (values.length - 1)) * W : W / 2, H - 4 - (v / max) * (H - 10)]);
  const d = pts.map((p, i) => `${i ? "L" : "M"}${p[0].toFixed(1)},${p[1].toFixed(1)}`).join(" ");
  return (
    <svg className={`ul-dov-spark is-${tone}`} viewBox={`0 0 ${W} ${H}`} aria-hidden="true">
      <path d={`${d} L${W},${H} L0,${H} Z`} className="ul-dov-spark__area" />
      <path d={d} className="ul-dov-spark__line" />
    </svg>
  );
}

function Kpi({ icon, tone, label, value, delta, spark, range }) {
  const up = delta != null && delta >= 0;
  return (
    <div className="ul-dov-kpi">
      <span className={`ul-dov-ico is-${tone}`}>{icon}</span>
      <div className="ul-dov-kpi__body">
        <span className="ul-dov-kpi__label">{label}</span>
        <span className="ul-dov-kpi__value">{value}</span>
        <span className="ul-dov-kpi__delta">
          {delta == null ? <em>No earlier data to compare</em> : (<><b className={up ? "is-up" : "is-down"}>{up ? "↑" : "↓"} {Math.abs(delta)}%</b> vs previous {range} days</>)}
        </span>
      </div>
      {spark && <Spark values={spark} tone={tone === "green" ? "green" : "red"} />}
    </div>
  );
}

const pct = (a, b) => (b > 0 ? Math.round(((a - b) / b) * 100) : null);
const num = (v) => Number(v || 0);

export default function DiscountOverview() {
  const [range, setRange] = useState(14);
  const cur = dayRange(range);
  const prev = dayRange(range, range);
  // Stable request (date strings): one call for the window, one for the window before it.
  const result = useRpc(useCallback(
    () => Promise.all([discountsApi.analytics(cur.from, cur.to), discountsApi.analytics(prev.from, prev.to)]),
    [cur.from, cur.to, prev.from, prev.to]));

  const m = useMemo(() => {
    const [a, b] = result.data || [];
    if (!a) return null;
    const k = a.kpis || {}, pk = b?.kpis || {};
    const byDay = new Map((a.daily || []).map((d) => [String(d.day), d]));
    const days = [];
    for (let i = 0; i < range; i += 1) {
      const d = new Date(`${cur.from}T00:00:00`); d.setDate(d.getDate() + i);
      const p = (n) => String(n).padStart(2, "0");
      days.push(`${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`);
    }
    const reds = days.map((d) => num(byDay.get(d)?.redemptions));
    const given = days.map((d) => num(byDay.get(d)?.discount_inr));
    const top = a.top_discounts || [];
    const topCodes = [...top].sort((x, y) => num(y.redemptions) - num(x.redemptions)).slice(0, 5);
    const best = [...top].sort((x, y) => num(y.revenue_inr) - num(x.revenue_inr)).slice(0, 5);
    return {
      revenue: num(k.revenue_after_discount_inr), given: num(k.discount_given_inr), redeemed: num(k.redemptions),
      students: num(k.unique_students), active: num(a.active_discounts),
      d: { revenue: pct(num(k.revenue_after_discount_inr), num(pk.revenue_after_discount_inr)),
           given: pct(num(k.discount_given_inr), num(pk.discount_given_inr)),
           redeemed: pct(num(k.redemptions), num(pk.redemptions)) },
      s: { given, redeemed: reds },
      trend: days.map((d, i) => ({ x: d.slice(5), y: reds[i] })),
      topCodes, topMax: Math.max(1, ...topCodes.map((c) => num(c.redemptions))),
      best, bestTotal: Math.max(1, best.reduce((s, c) => s + num(c.revenue_inr), 0)),
    };
  }, [result.data, range, cur.from]);

  const head = (
    <div className="ul-dov-head">
      <span className="ul-dov-head__ico"><IconPercent size={22} /></span>
      <div className="ul-dov-head__text">
        <h3>Performance summary</h3>
        <p>Track the performance of your discounts and offers</p>
      </div>
      <select className="ul-dov-range" value={range} onChange={(e) => setRange(Number(e.target.value))} aria-label="Date range">
        {RANGES.map((r) => <option key={r.v} value={r.v}>{r.l}</option>)}
      </select>
    </div>
  );

  if (result.loading && !m) return <div className="ul-dov">{head}<div className="ul-edu-empty">Loading the performance summary…</div></div>;
  if (result.error || !m) {
    return (
      <div className="ul-dov">{head}
        <div className="ul-edu-empty">Couldn't load the performance summary. {result.error?.message}{" "}
          <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button>
        </div>
      </div>
    );
  }

  const list = m.revenue + m.given;
  const paidPct = list ? (m.revenue / list) * 100 : 0;

  return (
    <div className="ul-dov">
      {head}

      <div className="ul-dov-kpis">
        <Kpi tone="red" icon={<IconWallet size={18} />} label="Revenue from discounts" value={inr(m.revenue)} delta={m.d.revenue} range={range} />
        <Kpi tone="amber" icon={<IconPercent size={18} />} label="Total discounts given" value={inr(m.given)} delta={m.d.given} spark={m.s.given} range={range} />
        <Kpi tone="red" icon={<IconChart size={18} />} label="Coupon redemptions" value={m.redeemed} delta={m.d.redeemed} spark={m.s.redeemed} range={range} />
        <div className="ul-dov-kpi">
          <span className="ul-dov-ico is-green"><IconUsers size={18} /></span>
          <div className="ul-dov-kpi__body">
            <span className="ul-dov-kpi__label">Students who saved</span>
            <span className="ul-dov-kpi__value">{m.students}</span>
            <span className="ul-dov-kpi__delta"><em>{m.active} active discount{m.active === 1 ? "" : "s"} right now</em></span>
          </div>
        </div>
      </div>

      <div className="ul-dov-row">
        <section className="ul-dov-card">
          <header className="ul-dov-card__head">
            <span className="ul-dov-ico is-red"><IconChart size={16} /></span>
            <div><h4>Coupon redemptions — last {range} days</h4><p>Coupons redeemed per day</p></div>
            <span className="ul-dov-pill">Total redemptions: {m.redeemed}</span>
          </header>
          {m.redeemed === 0 ? <p className="ul-dsc-empty">No coupons were redeemed in this period.</p> : <LineChart points={m.trend} label="Redemptions" />}
        </section>

        <section className="ul-dov-card">
          <header className="ul-dov-card__head">
            <span className="ul-dov-ico is-red"><IconWallet size={16} /></span>
            <div><h4>Revenue from discounted purchases</h4><p>Amount actually paid after discounts</p></div>
            <span className="ul-dov-total"><small>Total (List Price)</small><b>{inr(list)}</b></span>
          </header>
          <div className="ul-dov-bignum">{inr(m.revenue)}</div>
          <div className="ul-dsc-split"><div className="ul-dsc-split__paid" style={{ width: `${paidPct}%` }} /><div className="ul-dsc-split__disc" style={{ width: `${list ? 100 - paidPct : 0}%` }} /></div>
          <div className="ul-dsc-split__legend">
            <span><i style={{ background: "var(--color-primary)" }} />Paid {inr(m.revenue)} {list ? `(${paidPct.toFixed(1)}%)` : ""}</span>
            <span><i style={{ background: "#ffd84d" }} />Discounted {inr(m.given)} {list ? `(${(100 - paidPct).toFixed(1)}%)` : ""}</span>
          </div>
          <div className="ul-dov-listrow"><span>List price of discounted purchases</span><b>{inr(list)}</b></div>
        </section>
      </div>

      <div className="ul-dov-row">
        <section className="ul-dov-card">
          <header className="ul-dov-card__head">
            <span className="ul-dov-ico is-red"><IconStar size={16} /></span>
            <div><h4>Most-used coupon codes</h4><p>By number of redemptions</p></div>
          </header>
          {m.topCodes.length === 0 ? <p className="ul-dsc-empty">No coupon was redeemed in this period.</p> : (
            <table className="ul-dov-table">
              <thead><tr><th>#</th><th>Coupon code</th><th>Redemptions</th><th>Usage</th></tr></thead>
              <tbody>
                {m.topCodes.map((c, i) => (
                  <tr key={c.discount_id}>
                    <td><span className="ul-dov-rank">{i + 1}</span></td>
                    <td><span className="ul-dov-code">{c.coupon_code}</span></td>
                    <td className="ul-dov-num">{num(c.redemptions)}</td>
                    <td><div className="ul-dov-bar"><div className="ul-dov-bar__track"><div style={{ width: `${(num(c.redemptions) / m.topMax) * 100}%` }} /></div><span>{Math.round((num(c.redemptions) / m.topMax) * 100)}%</span></div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </section>

        <section className="ul-dov-card">
          <header className="ul-dov-card__head">
            <span className="ul-dov-ico is-red"><IconChart size={16} /></span>
            <div><h4>Best-performing discounts</h4><p>By revenue from discounted purchases</p></div>
          </header>
          {m.best.length === 0 ? <p className="ul-dsc-empty">No discount earned revenue in this period.</p> : (
            <table className="ul-dov-table">
              <thead><tr><th>#</th><th>Discount name</th><th>Redemptions</th><th>Revenue (Discounted)</th><th>Performance</th></tr></thead>
              <tbody>
                {m.best.map((c, i) => (
                  <tr key={c.discount_id}>
                    <td><span className="ul-dov-rank">{i + 1}</span></td>
                    <td className="ul-dov-name">{c.name}</td>
                    <td className="ul-dov-num">{num(c.redemptions)}</td>
                    <td className="ul-dov-num">{inr(c.revenue_inr)}</td>
                    <td><div className="ul-dov-bar"><div className="ul-dov-bar__track"><div style={{ width: `${(num(c.revenue_inr) / m.bestTotal) * 100}%` }} /></div><span>{Math.round((num(c.revenue_inr) / m.bestTotal) * 100)}%</span></div></td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </section>
      </div>
    </div>
  );
}
