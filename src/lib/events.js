// Terminy wydarzeń: osobne dla kadry ('crew') i sztabu ('staff') – ta sama logika co w bazie (część 11)
const t = (v) => (v ? new Date(v).getTime() : Infinity);

export function trackEnds(e, track) {
  return t(track === 'staff' ? e.staff_ends_at : e.crew_ends_at) !== Infinity ? t(track === 'staff' ? e.staff_ends_at : e.crew_ends_at) : t(e.ends_at);
}
export function trackOpen(e, track, now = Date.now()) {
  // osobne przełączniki rekrutacji (część 13); starsza baza – wspólne „recruitment_open”
  const flag = track === 'staff' ? (e.staff_recruit_open ?? e.recruitment_open) : (e.crew_recruit_open ?? e.recruitment_open);
  if (e.status !== 'active' || !flag) return false;
  return now < t(track === 'staff' ? e.staff_recruit_until : e.crew_recruit_until) && now < trackEnds(e, track);
}
export const recruitOpen = (e, now) => trackOpen(e, 'crew', now) || trackOpen(e, 'staff', now);
export function eventFinished(e, now = Date.now()) {
  if (e.status === 'finished') return true;
  const ends = [e.crew_ends_at, e.staff_ends_at, e.ends_at].filter(Boolean).map(t);
  return ends.length > 0 && now > Math.max(...ends);
}
/** Najbliższy koniec otwartej rekrutacji – do opisu „Rekrutacja do …” */
export function recruitUntil(e, now = Date.now()) {
  const xs = ['crew', 'staff'].filter((k) => trackOpen(e, k, now)).map((k) => (k === 'staff' ? e.staff_recruit_until : e.crew_recruit_until));
  if (!xs.length || xs.some((x) => !x)) return null;
  return xs.reduce((a, b) => (new Date(a) > new Date(b) ? a : b));
}
