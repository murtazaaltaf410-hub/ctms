import { useEffect } from "react";
import { Link } from "react-router-dom";
import { useFees } from "./feesStore";

/** Home banner when a monthly fee is past its grace period. Hidden while payments are disabled. */
export default function FeeBanner() {
  const { fees, load } = useFees();
  useEffect(() => { load(); }, [load]);
  if (fees?.fee_status !== "overdue") return null;
  return (
    <p className="banner fee-overdue" role="alert">
      Your transport fee is overdue. <Link to="/fees">Pay fees</Link>
    </p>
  );
}
