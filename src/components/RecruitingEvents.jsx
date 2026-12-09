import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { PartyPopper, ChevronRight } from 'lucide-react';
import { api } from '../api';
import { eventFinished, trackOpen } from '../lib/events';

const fmt = (v) => new Date(v).toLocaleString('pl-PL', { day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' });

/** Wydarzenia z otwartą rekrutacją – pozycje listy (strona główna i „Ważne”) */
export function recruitingEvents(events = []) {
  return events.filter((e) => !eventFinished(e) && (trackOpen(e, 'crew') || trackOpen(e, 'staff')));
}

export function RecruitingItems({ events, myEv = [] }) {
  return recruitingEvents(events).map((e) => {
    const mine = myEv.find((m) => m.event_id === e.id && m.status !== 'rejected');
    const parts = [];
    if (trackOpen(e, 'crew')) parts.push(`kadra${e.crew_recruit_until ? ` do ${fmt(e.crew_recruit_until)}` : ''}`);
    if (trackOpen(e, 'staff')) parts.push(`sztab${e.staff_recruit_until ? ` do ${fmt(e.staff_recruit_until)}` : ''}`);
    return (
      <Link key={e.id} to={`/wydarzenia/${e.id}`} className="list-item" style={{ alignItems: 'flex-start' }}>
        <div className="stat-icon" style={{ width: 36, height: 36, borderRadius: 10, background: e.color, color: '#fff', flexShrink: 0 }}>
          <PartyPopper size={18} />
        </div>
        <div style={{ minWidth: 0, flex: 1 }}>
          <b className="truncate" style={{ display: 'block' }}>
            Rekrutacja: {e.name}
          </b>
          <div className="small muted">{parts.join(' · ')}</div>
          <div className="tiny" style={{ marginTop: 2, color: mine ? 'var(--success)' : 'var(--sky-700)' }}>
            {mine ? (mine.status === 'accepted' ? 'Jesteś w zespole' : 'Zgłoszenie wysłane') : 'Zgłoś się →'}
          </div>
        </div>
        <ChevronRight size={18} className="muted" />
      </Link>
    );
  });
}

/** Samodzielna karta (strona „Ważne”) */
export default function RecruitingCard() {
  const [d, setD] = useState(null);
  useEffect(() => {
    Promise.all([api.listEvents(), api.listMyEventMemberships()])
      .then(([events, myEv]) => setD({ events, myEv }))
      .catch(() => setD({ events: [], myEv: [] }));
  }, []);
  if (!d || recruitingEvents(d.events).length === 0) return null;
  return (
    <div className="card" style={{ marginBottom: 18 }}>
      <div className="card-head">
        <h2>Otwarte rekrutacje</h2>
      </div>
      <div className="list">
        <RecruitingItems events={d.events} myEv={d.myEv} />
      </div>
    </div>
  );
}
