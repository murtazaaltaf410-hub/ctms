import { useEffect } from "react";
import { NavLink, Outlet } from "react-router-dom";
import { useAuth } from "../auth/authStore";
import { useFees } from "../features/student/feesStore";
export default function Layout() {
  const { user, logout } = useAuth();
  const student = user?.role === "student";
  const hasFees = useFees((s) => s.fees !== null);
  // Fees nav only once GET /me/fees answered (404 = payments disabled; 403 = not approved yet).
  useEffect(() => { const store = useFees.getState(); store.reset(); if (student) store.load(); }, [student, user?.id]);
  return (
    <>
      <header className="top">
        <b>CTMS</b>
        <nav className="tabs" aria-label="Main navigation">
          {student && <NavLink to="/home">Live</NavLink>}
          {student && <NavLink to="/map">Map</NavLink>}
          {student && <NavLink to="/announcements">Notices</NavLink>}
          {student && <NavLink to="/routes">Stops</NavLink>}
          {student && hasFees && <NavLink to="/fees">Fees</NavLink>}
          {user?.role === "driver" && <NavLink to="/driver">Trip</NavLink>}
          {user?.role === "admin" && <NavLink to="/admin">Admin</NavLink>}
        </nav>
        <span className="muted">{user?.name}</span>
        <button className="ghost" onClick={logout}>Sign out</button>
      </header>
      <Outlet />
    </>
  );
}
