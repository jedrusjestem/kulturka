import { Link } from 'react-router-dom';
import { ArrowLeft, ShieldCheck } from 'lucide-react';
import { useAuth } from '../auth';

/** Klauzula informacyjna RODO – dostępna bez logowania */
export default function Privacy() {
  const { session } = useAuth();
  return (
    <div className="privacy-page">
      <Link to="/" className="btn btn-ghost btn-sm" style={{ marginBottom: 12 }}>
        <ArrowLeft size={16} /> {session ? 'Wróć' : 'Wróć do logowania'}
      </Link>
      <div className="card card-pad stack privacy-text">
        <h1 className="row" style={{ gap: 10 }}>
          <ShieldCheck size={26} color="var(--sky-600)" /> Prywatność i dane osobowe
        </h1>
        <p className="muted small">Klauzula informacyjna aplikacji Kulturka (art. 13 RODO).</p>

        <h3>Kto przetwarza dane</h3>
        <p>
          Administratorem danych jest Samorząd Studencki Politechniki Wrocławskiej. Dane przetwarza Komisja Kultury i Projektów (KKiP SS PWr) wyłącznie w celu
          organizacji pracy komisji. W sprawach danych osobowych kontaktuj się z przewodniczącym komisji albo przez „Zgłoś problem” w aplikacji.
        </p>

        <h3>Jakie dane i po co</h3>
        <ul>
          <li>
            <b>Konto i profil</b> (imię i nazwisko, e-mail, wydział, kierunek, rok, zdjęcie, opis, linki) – logowanie, lista członków, kontakt w sprawach
            komisji. Widoczność większości pól profilu ustawiasz sam(a).
          </li>
          <li>
            <b>Dane poufne</b> (telefon, numer indeksu, opcjonalnie data urodzenia) – widzi je tylko zarząd komisji; służą do kontaktu i formalności
            (np. zgłoszenia uczestników wydarzeń).
          </li>
          <li>
            <b>Obecność na spotkaniach</b> – lista obecności i frekwencja. Na spotkaniach ogólnych obecność można potwierdzić bez logowania, wybierając
            siebie z listy członków (lista zawiera tylko imiona i nazwiska).
          </li>
          <li>
            <b>Treści</b> (ogłoszenia, posty, komentarze, zgłoszenia do zarządu). Zgłoszenie anonimowe nie zapisuje, kto je wysłał.
          </li>
        </ul>

        <h3>Podstawa i czas przechowywania</h3>
        <p>
          Dane przetwarzamy na podstawie Twojej zgody wyrażonej przy rejestracji (art. 6 ust. 1 lit. a RODO) oraz prawnie uzasadnionego interesu w
          organizacji pracy komisji (art. 6 ust. 1 lit. f RODO). Przechowujemy je, dopóki jesteś członkiem komisji; po odejściu z komisji zarząd usuwa
          konto albo dane poufne. Listy obecności mogą być przechowywane w dokumentacji komisji.
        </p>

        <h3>Gdzie są dane</h3>
        <p>
          Baza danych działa w usłudze Supabase, agendy i listy obecności są w Google Docs i Google Sheets na koncie komisji,
          a e-maile wysyła Google. Raz w tygodniu powstaje kopia zapasowa na Dysku Google komisji.
        </p>

        <h3>Twoje prawa</h3>
        <p>
          Masz prawo dostępu do swoich danych, ich poprawienia, usunięcia, ograniczenia przetwarzania, przeniesienia oraz wycofania zgody w dowolnym
          momencie. Większość danych zmienisz w swoim profilu, a konto usuniesz sam(a) w „Edytuj profil”. Przysługuje Ci też skarga do Prezesa Urzędu
          Ochrony Danych Osobowych.
        </p>
      </div>
    </div>
  );
}
