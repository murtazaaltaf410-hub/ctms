import { useEffect, useState, type FormEvent } from "react";
import { Outlet } from "react-router-dom";
import { ApiError, get, listAll, put, putRaw } from "../../api/client";
import { paths } from "../../api/endpoints";
import type { Registration, RegistrationInput, RouteDto } from "../../api/types";
import { useAuth } from "../../auth/authStore";

const emptyForm: RegistrationInput = {
  full_name: "", phone: "", department: "", enrollment_no: "", home_address: "", route_id: "",
  requested_bus_label: null, claims_registered: false,
};

async function resizePhoto(file: File): Promise<Blob> {
  const image = await createImageBitmap(file);
  let width = image.width;
  let height = image.height;
  const maxSide = 1280;
  if (Math.max(width, height) > maxSide) {
    const scale = maxSide / Math.max(width, height);
    width = Math.round(width * scale);
    height = Math.round(height * scale);
  }
  const canvas = document.createElement("canvas");
  const context = canvas.getContext("2d");
  if (!context) throw new Error("Your browser cannot prepare this photo.");
  for (let quality = 0.85; quality >= 0.45; quality -= 0.1) {
    canvas.width = width;
    canvas.height = height;
    context.drawImage(image, 0, 0, width, height);
    const result = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/jpeg", quality));
    if (result && result.size <= 300 * 1024) return result;
    width = Math.round(width * 0.8);
    height = Math.round(height * 0.8);
  }
  throw new Error("The photo could not be reduced below 300 KB. Choose a smaller photo.");
}

function RegistrationForm() {
  const [routes, setRoutes] = useState<RouteDto[]>([]);
  const [form, setForm] = useState(emptyForm);
  const [photo, setPhoto] = useState<File | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);

  useEffect(() => { listAll<RouteDto>(paths.routes).then(setRoutes).catch(() => setError("Routes could not be loaded.")); }, []);
  const update = (key: keyof RegistrationInput, value: string | boolean | null) => setForm((current) => ({ ...current, [key]: value }));

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!photo) { setError("Please add a photo for your registration."); return; }
    setSubmitting(true); setError(null);
    try {
      await put<void>(paths.consents, { kind: "privacy_notice", version: "1.0" });
      await put<Registration>(paths.registration, form);
      await putRaw<Registration>(paths.registrationPhoto, await resizePhoto(photo), "image/jpeg");
      window.location.reload();
    } catch (cause) {
      setError(cause instanceof ApiError ? cause.message : cause instanceof Error ? cause.message : "Registration could not be submitted.");
    } finally { setSubmitting(false); }
  }

  return <main className="page"><div className="card"><h2>Student registration</h2>
    <p className="muted">Submit your details for approval before live bus tracking is available.</p>
    <form onSubmit={submit}>
      <label>Full name<input required value={form.full_name} onChange={(e) => update("full_name", e.target.value)} /></label>
      <label>Phone<input required type="tel" value={form.phone} onChange={(e) => update("phone", e.target.value)} /></label>
      <label>Department<input required value={form.department} onChange={(e) => update("department", e.target.value)} /></label>
      <label>Enrollment number<input required value={form.enrollment_no} onChange={(e) => update("enrollment_no", e.target.value)} /></label>
      <label>Home address<textarea required value={form.home_address} onChange={(e) => update("home_address", e.target.value)} /></label>
      <label>Route<select required value={form.route_id} onChange={(e) => update("route_id", e.target.value)}><option value="">Select a route</option>{routes.map((route) => <option key={route.id} value={route.id}>{route.name}</option>)}</select></label>
      <label>Preferred bus (optional)<input value={form.requested_bus_label ?? ""} onChange={(e) => update("requested_bus_label", e.target.value || null)} /></label>
      <label>Photo<input required type="file" accept="image/jpeg,image/png" onChange={(e) => setPhoto(e.target.files?.[0] ?? null)} /></label>
      <label><input type="checkbox" checked={form.claims_registered} onChange={(e) => update("claims_registered", e.target.checked)} /> I confirm that I am registered with the transport facility.</label>
      <label><input required type="checkbox" /> I acknowledge the privacy notice, version 1.0.</label>
      {error && <p className="error" role="alert">{error}</p>}
      <button disabled={submitting}>{submitting ? "Submitting…" : "Submit registration"}</button>
    </form>
  </div></main>;
}

function RegistrationStatus({ registration }: { registration: Registration }) {
  const rejected = registration.status === "rejected";
  return <main className="page"><div className="card"><h2>{rejected ? "Registration needs attention" : "Registration pending"}</h2>
    <p>{rejected ? "Your registration was not approved." : "Your registration is awaiting review. Live bus tracking will be available after approval."}</p>
    {registration.admin_note && <p className="banner">{registration.admin_note}</p>}
  </div></main>;
}

export function RequireApproved() {
  const user = useAuth((state) => state.user);
  const [registration, setRegistration] = useState<Registration | null | undefined>(undefined);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (user?.role !== "student") return;
    get<Registration | null>(paths.registration).then(setRegistration).catch((cause) => setError(cause instanceof ApiError ? cause.message : "Registration could not be loaded."));
  }, [user?.role]);

  if (user?.role !== "student") return <Outlet />;
  if (error) return <p className="center error" role="alert">{error}</p>;
  if (registration === undefined) return <p className="center">Loading registration…</p>;
  if (registration === null) return <RegistrationForm />;
  if (registration.status !== "approved") return <RegistrationStatus registration={registration} />;
  return <Outlet />;
}
