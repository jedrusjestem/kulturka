import { useEffect, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { CheckCircle2, XCircle, Clock, ScanLine, CalendarDays } from 'lucide-react';
import { api } from '../api';
import { useAuth } from '../auth';
import { ScanRoomCode } from '../components/CheckIn';
import { CHECKIN_WINDOW_SECONDS } from '../lib/qr';
import { fmtTime, fmtWeekday } from '../lib/format';

/** Podstrona po zeskanowaniu kodu z sali: członek potwierdza swoją obecność */
export default function SelfCheckIn() {
  const { mid, w, code } = useParams();
  const { profile } = useAuth();
  const [meeting, setMeeting] = useState(undefined);
  const [left, setLeft] = useState(0);
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState(null);
  const [scan, setScan] = useState(false);
  const expiresAt = (Number(w) + 2) * CHECKIN_WINDOW_SECONDS * 1000;

  useEffect(() => {
    setResult(null);
    api.getMeeting(mid).then(setMeeting).catch(() => setMeeting(null));
  }, [mid, w, code]);
  useEffect(() => {
    const tick = () => setLeft(Math.max(0, Math.ceil((expiresAt - Date.now()) / 1000)));
    tick();
    const iv = setInterval(tick, 250);
    return () => clearInterval(iv);
  }, [expiresAt]);

  const confirmPresence = async () => {
    setBusy(true);
    try {
      setResult(await api.selfCheckIn(mid, Number(w), code));
    } catch (e) {
      setResult({ ok: false, error: e.message });
    } finally {
      setBusy(false);
    }
  };

  const expired = left <= 0 && !result;

  return (
    <div style={{ maxWidth: 460, margin: '0 auto' }}>
      <div className="card card-pad center stack" style={{ alignItems: 'center', gap: 14 }}>
        {meeting && (
          <div>
            <div className="row small muted" style={{ justifyContent: 'center', gap: 6 }}>
              <CalendarDays size={15} /> {fmtWeekday(meeting.starts_at)}, {fmtTime(meeting.starts_at)}
            </div>
            <h1 style={{ fontSize: 22, marginTop: 4 }}>{meeting.title}</h1>
          </div>
        )}
        {meeting === null && <h2>Spotkanie</h2>}

        {result?.ok ? (
          <>
            <CheckCircle2 size={72} color="var(--success)" />
            <h2>{result.already ? 'Obecność była już zapisana' : 'Obecność potwierdzona!'}</h2>
            <p className="muted small">Dzięki, {profile.full_name.split(' ')[0]} – możesz schować telefon 🙂</p>
            <Link to={`/spotkania/${mid}`} className="btn btn-secondary">
              Szczegóły spotkania
            </Link>
          </>
        ) : result ? (
          <>
            <XCircle size={64} color="var(--danger)" />
            <h2>Nie udało się</h2>
            <p className="muted">{result.error}</p>
            <button className="btn btn-primary" onClick={() => setScan(true)}>
              <ScanLine size={17} /> Zeskanuj ponownie
            </button>
          </>
        ) : expired ? (
          <>
            <Clock size={64} color="var(--warning)" />
            <h2>Kod wygasł</h2>
            <p className="muted small">Kody z sali są ważne tylko przez chwilę (zabezpieczenie przed zdjęciami i zrzutami ekranu). Zeskanuj aktualny kod.</p>
            <button className="btn btn-primary" onClick={() => setScan(true)}>
              <ScanLine size={17} /> Zeskanuj kod z sali
            </button>
          </>
        ) : (
          <>
            <p className="muted">Potwierdź, że jesteś na spotkaniu.</p>
            <button className="btn btn-primary btn-block checkin-confirm" disabled={busy} onClick={confirmPresence}>
              <CheckCircle2 size={22} /> {busy ? 'Zapisywanie…' : 'Jestem obecny/a'}
            </button>
            <span className="tiny muted">Kod ważny jeszcze {left}s</span>
          </>
        )}
      </div>
      {scan && <ScanRoomCode onClose={() => setScan(false)} />}
    </div>
  );
}
