import { NavLink, Outlet } from "react-router-dom";
import { useAuth } from "../auth/authStore";
export default function Layout() {
  const { user, logout } = useAuth();
  const student = user?.role === "student";
  return (
    <>
      <header className="top">
        <b>CTMS</b>
        <nav className="tabs" aria-label="Main navigation">
          {student && <NavLink to="/home">Live</NavLink>}
          {student && <NavLink to="/map">Map</NavLink>}
          {student && <NavLink to="/announcements">Notices</NavLink>}
          {student && <NavLink to="/routes">Stops</NavLink>}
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
