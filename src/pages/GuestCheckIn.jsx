import { useEffect, useMemo, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import { CheckCircle2, XCircle, Search, ScanLine, UserCheck, LogIn, Check } from 'lucide-react';
import { api } from '../api';
import { Logo, Modal, Spinner } from '../components/ui';
import MemberBadges from '../components/MemberBadges';
import { ScanRoomCode } from '../components/CheckIn';
import { bySurname, nameKey } from '../lib/roster';

/**
 * Obecność bez logowania (spotkania ogólne): po zeskanowaniu kodu z sali
 * wybierasz siebie z listy członków komisji.
 */
export default function GuestCheckIn() {
  const { mid, w, code } = useParams();
  const lockKey = `kk-guest-${mid}`;
  const [data, setData] = useState(undefined);
  const [q, setQ] = useState('');
  const [pick, setPick] = useState(null);
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(null);
  const [scan, setScan] = useState(false);
  const [mine, setMine] = useState(() => {
    try {
      return JSON.parse(localStorage.getItem(lockKey) || 'null');
    } catch {
      return null;
    }
  });

  useEffect(() => {
    setData(undefined);
    setDone(null);
    api
      .guestRoster(mid, Number(w), code)
      .then(setData)
      .catch((e) => setData({ ok: false, error: e.message }));
  }, [mid, w, code]);

  const people = useMemo(() => {
    if (!data?.ok) return [];
    const words = nameKey(q).split(' ').filter(Boolean);
    return data.people
      .filter((p) => words.every((x) => nameKey(p.name).split(' ').some((part) => part.startsWith(x))))
      .sort((a, b) => bySurname(a.name, b.name));
  }, [data, q]);

  const confirmPick = async () => {
    setBusy(true);
    try {
      const r = await api.guestCheckIn(mid, data.window, data.ticket, pick.kind, pick.id);
      setPick(null);
      if (r.ok) {
        const m = { name: r.name, at: new Date().toISOString() };
        localStorage.setItem(lockKey, JSON.stringify(m));
        setMine(m);
        setDone(r);
      } else {
        setData({ ok: false, error: r.error, expired: r.expired });
      }
    } catch (e) {
      setPick(null);
      setData({ ok: false, error: e.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="guest-page">
      <header className="guest-head">
        <Logo size={40} />
        <div>
          <b>KULTURKA</b>
          <span>Potwierdzenie obecności</span>
        </div>
      </header>

      <div className="guest-body">
        {data === undefined ? (
          <Spinner center />
        ) : done || (mine && data?.ok) ? (
          <div className="card card-pad center stack" style={{ alignItems: 'center', gap: 12 }}>
            <CheckCircle2 size={72} color="var(--success)" />
            <h2>{done ? (done.already ? 'Obecność była już zapisana' : 'Obecność potwierdzona!') : 'Obecność już potwierdzona'}</h2>
            <p className="muted">
              {done ? done.name : mine.name}
              {data?.title ? ` · ${data.title}` : ''}
            </p>
            <p className="small muted">
              {done ? 'Dzięki! Możesz schować telefon 🙂' : 'Na tym telefonie potwierdzono już obecność na tym spotkaniu.'}
            </p>
            <div className="alert" style={{ textAlign: 'left', fontSize: 13.5 }}>
              <UserCheck size={18} />
              <div>
                Załóż konto w Kulturce na to samo imię i nazwisko – przypiszemy je do Ciebie automatycznie, razem z tą obecnością.
              </div>
            </div>
            <Link to="/rejestracja" className="btn btn-primary">
              Załóż konto
            </Link>
          </div>
        ) : !data.ok ? (
          <div className="card card-pad center stack" style={{ alignItems: 'center', gap: 12 }}>
            <XCircle size={64} color="var(--danger)" />
            <h2>{data.expired ? 'Kod wygasł' : 'Nie udało się'}</h2>
            <p className="muted">{data.error}</p>
            <button className="btn btn-primary" onClick={() => setScan(true)}>
              <ScanLine size={17} /> Zeskanuj kod ponownie
            </button>
            <Link to="/" className="btn btn-ghost">
              <LogIn size={16} /> Zaloguj się
            </Link>
          </div>
        ) : (
          <>
            <div className="guest-intro">
              <h1>{data.title}</h1>
              <p className="small muted">Znajdź siebie na liście i dotknij swojego imienia i nazwiska.</p>
            </div>
            <div className="guest-search">
              <div className="input-icon">
                <Search size={18} />
                <input
                  className="input"
                  type="search"
                  autoFocus
                  value={q}
                  onChange={(e) => setQ(e.target.value)}
                  placeholder="Wpisz imię lub nazwisko…"
                  autoComplete="off"
                  enterKeyHint="search"
                />
              </div>
            </div>
            <div className="card guest-list">
              {people.map((p) => (
                <button key={p.kind + p.id} className="guest-row" disabled={p.present} onClick={() => setPick(p)}>
                  <span className="guest-name">
                    {p.name}
                    <MemberBadges name={p.name} stary={p.stary} e={p.e} />
                  </span>
                  {p.present ? (
                    <span className="badge badge-success">
                      <Check size={13} /> obecny/a
                    </span>
                  ) : (
                    <span className="guest-go">To ja</span>
                  )}
                </button>
              ))}
              {people.length === 0 && (
                <div className="center small muted" style={{ padding: 24 }}>
                  Nie ma takiej osoby na liście. Podejdź do osoby sprawdzającej obecność albo{' '}
                  <Link to="/">zaloguj się</Link>.
                </div>
              )}
            </div>
            <p className="tiny muted center" style={{ margin: '14px 0 30px' }}>
              Lista zawiera tylko imiona i nazwiska członków komisji. Zaznaczaj wyłącznie siebie – zarząd widzi wszystkie zaznaczenia.{' '}
              <Link to="/prywatnosc">Prywatność</Link>
            </p>
          </>
        )}
      </div>

      {pick && (
        <Modal
          title="Potwierdzasz obecność?"
          onClose={() => !busy && setPick(null)}
          width={420}
          footer={
            <>
              <button className="btn btn-ghost" onClick={() => setPick(null)} disabled={busy}>
                Anuluj
              </button>
              <button className="btn btn-primary" onClick={confirmPick} disabled={busy}>
                <CheckCircle2 size={17} /> {busy ? 'Zapisywanie…' : 'Tak, to ja'}
              </button>
            </>
          }
        >
          <p>
            Jestem <b>{pick.name}</b> i jestem na spotkaniu „{data.title}”.
          </p>
        </Modal>
      )}
      {scan && <ScanRoomCode onClose={() => setScan(false)} />}
    </div>
  );
}
