import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { Plus, Search, Trash2, Link2, Unlink, Info, ListChecks, Pencil } from 'lucide-react';
import { api } from '../api';
import { Empty, Modal, Spinner, useConfirm, useToast } from './ui';
import MemberBadges from './MemberBadges';
import { bySurname, nameKey, staryLabel } from '../lib/roster';

/** Panel zarządu → lista członków komisji (także osób bez konta) */
export default function RosterAdmin({ people, reload }) {
  const toast = useToast();
  const confirm = useConfirm();
  const [roster, setRoster] = useState(null);
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState('all');
  const [adding, setAdding] = useState(false);
  const [linking, setLinking] = useState(null);
  const [editing, setEditing] = useState(null);

  const load = useCallback(() => api.listRoster({ withPrivate: true }).then(setRoster).catch((e) => toast.error(e)), [toast]);
  useEffect(() => {
    load();
  }, [load]);

  const byId = useMemo(() => Object.fromEntries((people || []).map((p) => [p.id, p])), [people]);
  const list = useMemo(() => {
    if (!roster) return [];
    const words = nameKey(q).split(' ').filter(Boolean);
    return roster
      .filter((r) => (filter === 'nolink' ? !r.profile_id : filter === 'linked' ? !!r.profile_id : true))
      .filter((r) => words.every((w) => nameKey([r.full_name, byId[r.profile_id]?.full_name, r.email, r.student_id, r.lp && `lp${r.lp}`].filter(Boolean).join(' ')).includes(w)))
      .sort((a, b) => (a.lp || 1e9) - (b.lp || 1e9) || bySurname(a.full_name, b.full_name));
  }, [roster, q, filter, byId]);

  if (!roster) return <Spinner center />;

  const patch = async (r, change) => {
    setRoster((xs) => xs.map((x) => (x.id === r.id ? { ...x, ...change } : x)));
    try {
      await api.saveRosterEntry({ id: r.id, ...change });
    } catch (e) {
      toast.error(e);
      load();
    }
  };
  const remove = async (r) => {
    if (!(await confirm({ title: 'Usunąć z listy?', message: `${r.full_name} zniknie z listy członków (konto w aplikacji, jeśli jest, zostaje).`, confirmText: 'Usuń', danger: true })))
      return;
    try {
      await api.deleteRosterEntry(r.id);
      load();
    } catch (e) {
      toast.error(e);
    }
  };
  const unlink = async (r) => {
    try {
      await api.linkRoster(r.id, null);
      load();
    } catch (e) {
      toast.error(e);
    }
  };
  const linkedCount = roster.filter((r) => r.profile_id).length;

  return (
    <div className="stack" style={{ gap: 16 }}>
      <div className="alert" style={{ fontSize: 13.5 }}>
        <Info size={18} />
        <div>
          Lista członków komisji – także osób, które nie mają jeszcze konta. Na <b>spotkaniach ogólnych</b> każdy może po zeskanowaniu kodu z sali zaznaczyć
          siebie z tej listy bez logowania. Gdy ktoś zarejestruje się <b>adresem e-mail z tej listy</b>, konto zostaje od razu przypisane (bez
          akceptacji), razem z wcześniejszymi obecnościami i numerem indeksu. E-maile i numery indeksów widzi tylko zarząd.
        </div>
      </div>
      <div className="row row-wrap" style={{ gap: 12 }}>
        <div className="input-icon" style={{ flex: '1 1 240px' }}>
          <Search size={18} />
          <input className="input" type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Szukaj na liście…" />
        </div>
        <div className="tabs">
          {[
            ['all', `Wszyscy (${roster.length})`],
            ['nolink', `Bez konta (${roster.length - linkedCount})`],
            ['linked', `Z kontem (${linkedCount})`],
          ].map(([k, l]) => (
            <button key={k} className={`tab ${filter === k ? 'active' : ''}`} onClick={() => setFilter(k)}>
              {l}
            </button>
          ))}
        </div>
        <button className="btn btn-primary" onClick={() => setAdding(true)}>
          <Plus size={16} /> Dodaj osoby
        </button>
      </div>

      <div className="card list">
        {list.map((r) => {
          const acc = byId[r.profile_id];
          return (
            <div key={r.id} className="list-item roster-row">
              <div style={{ flex: '1 1 200px', minWidth: 0 }}>
                <b className="small" style={{ display: 'inline-flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
                  <span className="muted" style={{ minWidth: 26, fontWeight: 500 }} title="Lp. w pliku obecności">
                    {r.lp ? `${r.lp}.` : '–'}
                  </span>
                  {r.full_name}
                  <MemberBadges name={r.full_name} stary={r.badge_stary} e={r.badge_e} />
                </b>
                <div className="tiny muted">
                  {acc ? (
                    <>
                      konto: <Link to={`/u/${acc.id}`}>{acc.full_name}</Link>
                    </>
                  ) : r.profile_id ? (
                    'konto (niewidoczne)'
                  ) : (
                    'bez konta'
                  )}
                  {(r.email || r.student_id) && (
                    <span>
                      {' · '}
                      {r.email}
                      {r.email && r.student_id ? ' · ' : ''}
                      {r.student_id && `indeks ${r.student_id}`}
                    </span>
                  )}
                </div>
              </div>
              <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
                <label className={`chip-toggle ${r.badge_stary ? 'on' : ''}`}>
                  <input type="checkbox" checked={r.badge_stary} onChange={(e) => patch(r, { badge_stary: e.target.checked })} />
                  {staryLabel(r.full_name)}
                </label>
                <label className={`chip-toggle ${r.badge_e ? 'on' : ''}`}>
                  <input type="checkbox" checked={r.badge_e} onChange={(e) => patch(r, { badge_e: e.target.checked })} />
                  [E]
                </label>
                {r.profile_id ? (
                  <button className="btn btn-ghost btn-sm" onClick={() => unlink(r)} title="Odepnij konto">
                    <Unlink size={15} />
                  </button>
                ) : (
                  <button className="btn btn-ghost btn-sm" onClick={() => setLinking(r)} title="Przypisz konto">
                    <Link2 size={15} /> Przypisz
                  </button>
                )}
                <button className="btn btn-ghost btn-sm" onClick={() => setEditing(r)} title="Edytuj dane" aria-label="Edytuj dane">
                  <Pencil size={15} />
                </button>
                <button className="btn btn-ghost btn-sm" onClick={() => remove(r)} title="Usuń z listy" aria-label="Usuń z listy">
                  <Trash2 size={15} />
                </button>
              </div>
            </div>
          );
        })}
        {list.length === 0 && <Empty icon={ListChecks} title="Brak osób" />}
      </div>

      {adding && (
        <AddModal
          existing={roster}
          onClose={() => setAdding(false)}
          onDone={() => {
            setAdding(false);
            load();
          }}
        />
      )}
      {editing && (
        <EditModal
          entry={editing}
          existing={roster}
          onClose={() => setEditing(null)}
          onDone={() => {
            setEditing(null);
            load();
          }}
        />
      )}
      {linking && (
        <LinkModal
          entry={linking}
          people={(people || []).filter((p) => !roster.some((r) => r.profile_id === p.id) && !['admin', 'rejected'].includes(p.role))}
          onClose={() => setLinking(null)}
          onDone={() => {
            setLinking(null);
            load();
            reload?.();
          }}
        />
      )}
    </div>
  );
}

function AddModal({ existing, onClose, onDone }) {
  const toast = useToast();
  const [text, setText] = useState('');
  const [stary, setStary] = useState(false);
  const [e, setE] = useState(false);
  const [busy, setBusy] = useState(false);
  // linia: „Imię Nazwisko” albo „Imię Nazwisko; e-mail; nr indeksu” (także kolumny wklejone z arkusza)
  const names = text
    .split('\n')
    .map((line) => {
      const parts = line.split(/[;\t]/).map((x) => x.trim());
      const email = parts.find((x) => x.includes('@')) || '';
      const student_id = parts.slice(1).find((x) => /^\d{4,10}$/.test(x)) || '';
      return { full_name: parts[0].replace(/\s+/g, ' '), email: email.toLowerCase(), student_id };
    })
    .filter((x) => x.full_name.length >= 3);
  const keys = new Set(existing.map((r) => nameKey(r.full_name)));
  const fresh = [...new Map(names.filter((n) => !keys.has(nameKey(n.full_name))).map((n) => [nameKey(n.full_name), n])).values()];

  const submit = async () => {
    if (!fresh.length) return toast.error('Brak nowych osób do dodania');
    setBusy(true);
    try {
      // nowe osoby dostają kolejne numery Lp. (dopisywane na końcu pliku obecności)
      let next = Math.max(0, ...existing.map((r) => r.lp || 0));
      await api.addRosterNames(fresh.map((n) => ({ ...n, badge_stary: stary, badge_e: e, lp: ++next })));
      toast.success(`Dodano ${fresh.length} ${fresh.length === 1 ? 'osobę' : 'osób'}`);
      onDone();
    } catch (err) {
      toast.error(err);
      setBusy(false);
    }
  };

  return (
    <Modal
      title="Dodaj osoby do listy"
      onClose={onClose}
      footer={
        <>
          <button className="btn btn-ghost" onClick={onClose}>
            Anuluj
          </button>
          <button className="btn btn-primary" onClick={submit} disabled={busy || !fresh.length}>
            {busy ? 'Dodawanie…' : `Dodaj (${fresh.length})`}
          </button>
        </>
      }
    >
      <div className="stack">
        <div className="field">
          <label>Jedna osoba w linii: imię i nazwisko; e-mail; nr indeksu</label>
          <textarea className="textarea" rows={8} value={text} onChange={(ev) => setText(ev.target.value)}
            placeholder={'Anna Kowalska; anna@gmail.com; 280123\nJan Nowak'} autoFocus />
          <span className="hint">
            {names.length - fresh.length > 0 ? `${names.length - fresh.length} już jest na liście – zostaną pominięte. ` : ''}Bez pseudonimów, tak jak
            w dokumentach. Nowe osoby dostaną kolejne numery Lp. (na końcu pliku obecności). E-mail i indeks są opcjonalne – z adresem z listy rejestracja przypisze konto automatycznie.
          </span>
        </div>
        <div className="row" style={{ gap: 8 }}>
          <label className={`chip-toggle ${stary ? 'on' : ''}`}>
            <input type="checkbox" checked={stary} onChange={(ev) => setStary(ev.target.checked)} /> Stary / Stara
          </label>
          <label className={`chip-toggle ${e ? 'on' : ''}`}>
            <input type="checkbox" checked={e} onChange={(ev) => setE(ev.target.checked)} /> [E]
          </label>
          <span className="tiny muted">odznaki dla wszystkich dodawanych</span>
        </div>
      </div>
    </Modal>
  );
}

function EditModal({ entry, existing, onClose, onDone }) {
  const toast = useToast();
  const [f, setF] = useState({ full_name: entry.full_name, email: entry.email || '', student_id: entry.student_id || '', lp: entry.lp || '' });
  const [busy, setBusy] = useState(false);
  const set = (k) => (e) => setF((x) => ({ ...x, [k]: e.target.value }));
  const submit = async (ev) => {
    ev.preventDefault();
    const full_name = f.full_name.trim().replace(/\s+/g, ' ');
    const email = f.email.trim().toLowerCase();
    if (full_name.length < 3) return toast.error('Podaj imię i nazwisko');
    if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return toast.error('Niepoprawny adres e-mail');
    if (existing.some((r) => r.id !== entry.id && nameKey(r.full_name) === nameKey(full_name))) return toast.error('Ta osoba już jest na liście');
    if (email && existing.some((r) => r.id !== entry.id && (r.email || '').toLowerCase() === email)) return toast.error('Ten e-mail ma już inna osoba z listy');
    const lp = f.lp === '' ? null : Number(f.lp);
    if (lp !== null && (!Number.isInteger(lp) || lp < 1)) return toast.error('Lp. musi być dodatnią liczbą całkowitą');
    const taken = lp && existing.find((r) => r.id !== entry.id && r.lp === lp);
    if (taken) return toast.error(`Lp. ${lp} ma już ${taken.full_name}`);
    setBusy(true);
    try {
      await api.saveRosterEntry({ id: entry.id, full_name, lp, email, student_id: f.student_id.trim() });
      toast.success('Zapisano');
      onDone();
    } catch (err) {
      toast.error(err);
      setBusy(false);
    }
  };
  return (
    <Modal title="Dane osoby z listy" onClose={onClose} width={480}>
      <form className="stack" onSubmit={submit}>
        <div className="field">
          <label>Imię i nazwisko</label>
          <input className="input" value={f.full_name} onChange={set('full_name')} required autoFocus />
        </div>
        <div className="field">
          <label>E-mail</label>
          <input className="input" type="email" value={f.email} onChange={set('email')} placeholder="adres z formularza" />
          <span className="hint">Rejestracja tym adresem od razu przypisze konto do tej osoby.</span>
        </div>
        <div className="grid grid-2" style={{ gap: 12 }}>
          <div className="field">
            <label>Numer indeksu</label>
            <input className="input" value={f.student_id} onChange={set('student_id')} maxLength={20} inputMode="numeric" />
          </div>
          <div className="field">
            <label>Lp. w pliku obecności</label>
            <input className="input" type="number" min={1} value={f.lp} onChange={set('lp')} placeholder="brak" />
            <span className="hint">Numer wiersza z kolumny „Lp.” – według niego układa się eksport 0/2.</span>
          </div>
        </div>
        <div className="row" style={{ justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="btn btn-ghost" onClick={onClose}>Anuluj</button>
          <button className="btn btn-primary" disabled={busy}>{busy ? 'Zapisywanie…' : 'Zapisz'}</button>
        </div>
      </form>
    </Modal>
  );
}

function LinkModal({ entry, people, onClose, onDone }) {
  const toast = useToast();
  const [q, setQ] = useState(entry.full_name.split(' ').slice(-1)[0]);
  const list = people.filter((p) => nameKey(p.full_name).includes(nameKey(q))).slice(0, 30);
  const link = async (p) => {
    try {
      await api.linkRoster(entry.id, p.id);
      toast.success(`Przypisano konto ${p.full_name}${p.role === 'pending' ? ' – i zatwierdzono jako członka' : ''}`);
      onDone();
    } catch (e) {
      toast.error(e);
    }
  };
  return (
    <Modal title={`Przypisz konto: ${entry.full_name}`} onClose={onClose} width={480}>
      <div className="stack">
        <div className="input-icon">
          <Search size={18} />
          <input className="input" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Szukaj konta…" autoFocus />
        </div>
        <div className="card list">
          {list.map((p) => (
            <button key={p.id} className="list-item" style={{ width: '100%', textAlign: 'left', border: 0, background: 'none', cursor: 'pointer' }} onClick={() => link(p)}>
              <div style={{ flex: 1 }}>
                <b className="small">{p.full_name}</b>
                <div className="tiny muted">{p.role === 'pending' ? 'czeka na akceptację – zostanie zatwierdzony' : p.email || ''}</div>
              </div>
              <Link2 size={16} />
            </button>
          ))}
          {list.length === 0 && <Empty title="Brak pasujących kont bez przypisania" />}
        </div>
      </div>
    </Modal>
  );
}
