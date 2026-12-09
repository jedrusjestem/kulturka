import { normalize } from './format';

/** Klucz do porównywania nazwisk (jak public.name_key w bazie) */
export const nameKey = (s = '') => normalize(String(s)).trim().replace(/\s+/g, ' ');

// męskie imiona zakończone na „a”
const MALE_A = ['kuba', 'barnaba', 'bonawentura', 'kosma', 'jarema'];

export function isFemaleName(fullName = '') {
  const first = nameKey(fullName).split(' ')[0] || '';
  return first.endsWith('a') && !MALE_A.includes(first);
}

/** Odznaka „Stary” / „Stara” zależnie od imienia */
export const staryLabel = (name) => (isFemaleName(name) ? 'Stara' : 'Stary');

/** Sortowanie po nazwisku (ostatni człon), potem po imieniu */
export function bySurname(a, b) {
  const sa = nameKey(a).split(' ');
  const sb = nameKey(b).split(' ');
  return (sa[sa.length - 1] || '').localeCompare(sb[sb.length - 1] || '', 'pl') || nameKey(a).localeCompare(nameKey(b), 'pl');
}
