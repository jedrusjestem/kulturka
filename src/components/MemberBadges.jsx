import { staryLabel } from '../lib/roster';

/** Odznaki z listy członków: „Stary / Stara” i „[E]” */
export default function MemberBadges({ name, stary, e }) {
  if (!stary && !e) return null;
  return (
    <span className="mbadges">
      {stary && (
        <span className="mbadge mbadge-stary" title={`${staryLabel(name)} – odznaka z listy członków`}>
          {staryLabel(name)}
        </span>
      )}
      {e && (
        <span className="mbadge mbadge-e" title="[E] – odznaka z listy członków">
          [E]
        </span>
      )}
    </span>
  );
}
