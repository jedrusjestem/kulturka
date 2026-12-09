import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router-dom';
import { Search, Users } from 'lucide-react';
import { api } from '../api';
import { Avatar, CustomRoleBadges, Empty, RoleBadge, Spinner } from '../components/ui';
import { ROLE_ORDER, isMemberRole } from '../lib/perms';
import { normalize } from '../lib/format';
import MemberBadges from '../components/MemberBadges';
import { bySurname } from '../lib/roster';

export default function Members() {
  const [people, setPeople] = useState(null);
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState('all');
  const [roster, setRoster] = useState([]);

  useEffect(() => {
    api.listProfiles().then(setPeople).catch(console.error);
    api.listRoster().then(setRoster).catch(() => {});
  }, []);
  const rosterByProfile = useMemo(() => Object.fromEntries(roster.filter((r) => r.profile_id).map((r) => [r.profile_id, r])), [roster]);
  const noAccount = useMemo(() => {
    const nq = normalize(q.trim());
    return roster
      .filter((r) => !r.profile_id && filter === 'all')
      .filter((r) => !nq || nq.split(/\s+/).every((w) => normalize(r.full_name).includes(w)))
      .sort((a, b) => bySurname(a.full_name, b.full_name));
  }, [roster, q, filter]);

  const list = useMemo(() => {
    if (!people) return [];
    const nq = normalize(q.trim());
    return people
      .filter((p) => (filter === 'alumni' ? p.role === 'alumni' : isMemberRole(p.role)))
      .filter((p) => filter !== 'board' || ['board', 'chair'].includes(p.role))
      .filter((p) => {
        if (!nq) return true;
        const hay = normalize(
          [p.full_name, p.faculty, p.study_field, p.bio, ...(p.assignments || []).map((a) => a.role?.name)].join(' ')
        );
        return nq.split(/\s+/).every((w) => hay.includes(w));
      })
      .sort((a, b) => ROLE_ORDER[a.role] - ROLE_ORDER[b.role] || a.full_name.localeCompare(b.full_name, 'pl'));
  }, [people, q, filter]);

  if (!people) return <Spinner center />;
  const hasAlumni = people.some((p) => p.role === 'alumni');

  return (
    <>
      <div className="page-head">
        <div>
          <h1>Członkowie</h1>
          <p>Wyszukaj osobę po imieniu, wydziale, kierunku albo roli.</p>
        </div>
      </div>
      <div className="row row-wrap" style={{ marginBottom: 18, gap: 12 }}>
        <div className="input-icon" style={{ flex: '1 1 260px' }}>
          <Search size={18} />
          <input className="input" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Szukaj…" type="search" />
        </div>
        <div className="tabs">
          <button className={`tab ${filter === 'all' ? 'active' : ''}`} onClick={() => setFilter('all')}>
            Wszyscy
          </button>
          <button className={`tab ${filter === 'board' ? 'active' : ''}`} onClick={() => setFilter('board')}>
            Zarząd
          </button>
          {hasAlumni && (
            <button className={`tab ${filter === 'alumni' ? 'active' : ''}`} onClick={() => setFilter('alumni')}>
              Byli członkowie
            </button>
          )}
        </div>
      </div>

      {list.length === 0 && noAccount.length === 0 ? (
        <div className="card">
          <Empty icon={Users} title="Nikogo nie znaleziono">
            Spróbuj innej frazy.
          </Empty>
        </div>
      ) : (
        <div className="member-grid">
          {list.map((p) => (
            <Link key={p.id} to={`/u/${p.id}`} className="card member-card">
              <Avatar profile={p} size={72} />
              <b>{p.full_name}</b>
              {rosterByProfile[p.id] && <MemberBadges name={p.full_name} stary={rosterByProfile[p.id].badge_stary} e={rosterByProfile[p.id].badge_e} />}
              <span className="small muted truncate" style={{ maxWidth: '100%' }}>
                {[p.study_field, p.study_year].filter(Boolean).join(' · ') || ' '}
              </span>
              <div className="tags">
                {p.role !== 'member' && <RoleBadge role={p.role} />}
                <CustomRoleBadges profile={p} />
              </div>
            </Link>
          ))}
        </div>
      )}
      {noAccount.length > 0 && (
        <>
          <h3 style={{ margin: '26px 0 6px' }}>Jeszcze bez konta ({noAccount.length})</h3>
          <p className="small muted" style={{ marginBottom: 12 }}>
            Osoby z listy członków komisji, które nie założyły jeszcze konta w Kulturce.
          </p>
          <div className="card noaccount-list">
            {noAccount.map((r) => (
              <div key={r.id} className="noaccount-item">
                <Avatar profile={{ full_name: r.full_name, avatar_url: '' }} size={30} />
                <span className="small">{r.full_name}</span>
                <MemberBadges name={r.full_name} stary={r.badge_stary} e={r.badge_e} />
              </div>
            ))}
          </div>
        </>
      )}
    </>
  );
}
