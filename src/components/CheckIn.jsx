import { useCallback, useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useNavigate } from 'react-router-dom';
import QRCode from 'qrcode';
import QrScanner from 'qr-scanner';
import { Shuffle, X, Users, ShieldCheck, CameraOff } from 'lucide-react';
import { api } from '../api';
import { Modal, useConfirm, useToast } from './ui';
import { CHECKIN_WINDOW_SECONDS, checkinUrl, checkinWindow, makeCheckinCode, parseCheckinUrl } from '../lib/qr';

/**
 * Ekran sali: duży kod QR zmieniający się co 5 min. Członek skanuje go i potwierdza obecność.
 * Zdjęcie / zrzut ekranu przestaje działać po 5–10 min, a „Przelosuj” unieważnia wszystkie stare kody.
 */
export function CheckInDisplay({ meeting, total, onClose }) {
  const toast = useToast();
  const confirm = useConfirm();
  const canvasRef = useRef(null);
  const [secret, setSecret] = useState(null);
  const [left, setLeft] = useState(CHECKIN_WINDOW_SECONDS);
  const [present, setPresent] = useState(null);
  const [error, setError] = useState('');

  const loadSecret = useCallback(async () => {
    try {
      const c = await api.getCheckin(meeting.id);
      if (!c?.secret) throw new Error('Brak dostępu do kodu sali');
      setSecret(c.secret);
    } catch (e) {
      setError(e.message);
    }
  }, [meeting.id]);

  // włącz sprawdzanie po otwarciu, wyłącz po zamknięciu
  useEffect(() => {
    let alive = true;
    api
      .setCheckinOpen(meeting.id, true)
      .then(() => alive && loadSecret())
      .catch((e) => setError(e.message));
    return () => {
      alive = false;
      api.setCheckinOpen(meeting.id, false).catch(() => {});
    };
  }, [meeting.id, loadSecret]);

  // ekran nie gaśnie, dopóki kod jest wyświetlany
  useEffect(() => {
    let lock = null;
    navigator.wakeLock?.request?.('screen').then((l) => (lock = l)).catch(() => {});
    return () => lock?.release?.().catch(() => {});
  }, []);

  // nowy kod co 5 min
  useEffect(() => {
    if (!secret) return;
    let last = -1;
    let stop = false;
    const tick = async () => {
      const now = Date.now();
      const w = checkinWindow(now);
      setLeft(CHECKIN_WINDOW_SECONDS - Math.floor((now / 1000) % CHECKIN_WINDOW_SECONDS));
      if (w !== last && canvasRef.current && !stop) {
        last = w;
        const code = await makeCheckinCode(secret, meeting.id, w);
        QRCode.toCanvas(canvasRef.current, checkinUrl(meeting.id, w, code), {
          width: 720,
          margin: 1,
          errorCorrectionLevel: 'M',
          color: { dark: '#0d2436', light: '#ffffff' },
        });
      }
    };
    tick();
    const iv = setInterval(tick, 500);
    return () => {
      stop = true;
      clearInterval(iv);
    };
  }, [secret, meeting.id]);

  // licznik obecnych
  useEffect(() => {
    const load = () =>
      Promise.all([api.listAttendance(meeting.id), meeting.is_general && !meeting.event_id ? api.listGuestAttendance(meeting.id).catch(() => []) : []])
        .then(([a, g]) => setPresent(a.filter((x) => x.present).length + g.length))
        .catch(() => {});
    load();
    const iv = setInterval(load, 5000);
    return () => clearInterval(iv);
  }, [meeting.id, meeting.is_general, meeting.event_id]);

  return createPortal(
    <div className="checkin-screen">
      <div className="checkin-top">
        <div style={{ minWidth: 0 }}>
          <b className="truncate" style={{ display: 'block' }}>
            {meeting.title}
          </b>
          <span className="small" style={{ opacity: 0.85 }}>
            {meeting.is_general && !meeting.event_id
              ? 'Zeskanuj aparatem telefonu – bez logowania, wybierz siebie z listy'
              : 'Zeskanuj aparatem albo w aplikacji: Start → „Zeskanuj kod z sali”'}
          </span>
        </div>
        <button className="checkin-close" onClick={onClose} aria-label="Zakończ">
          <X size={24} />
        </button>
      </div>

      {error ? (
        <div className="alert alert-danger" style={{ maxWidth: 420 }}>
          {error}
        </div>
      ) : (
        <div className="checkin-qr">
          <canvas ref={canvasRef} />
          <div className="qr-progress" style={{ marginTop: 14 }}>
            <div style={{ width: `${(left / CHECKIN_WINDOW_SECONDS) * 100}%` }} />
          </div>
          <div className="small muted center" style={{ marginTop: 8 }}>
            Nowy kod za {Math.floor(left / 60)}:{String(left % 60).padStart(2, '0')} · poprzedni kod działa jeszcze 5 min po zmianie
          </div>
        </div>
      )}

      <div className="checkin-bottom">
        <span className="checkin-count">
          <Users size={20} /> {present ?? '–'}
          {total ? ` / ${total}` : ''} obecnych
        </span>
        <div className="row" style={{ gap: 8 }}>
          <button
            className="btn"
            onClick={async () => {
              if (!(await confirm({ title: 'Przelosować kod?', message: 'Wszystkie wcześniejsze kody (także sfotografowane) natychmiast przestaną działać.', confirmText: 'Przelosuj' })))
                return;
              try {
                await api.rotateCheckin(meeting.id);
                await loadSecret();
                toast.success('Nowy kod – poprzednie nie działają');
              } catch (e) {
                toast.error(e);
              }
            }}
          >
            <Shuffle size={17} /> Przelosuj kod
          </button>
          <button className="btn btn-danger" onClick={onClose}>
            Zakończ
          </button>
        </div>
      </div>
      <div className="checkin-note">
        <ShieldCheck size={14} /> Po zamknięciu tego ekranu potwierdzanie kodem z sali jest wyłączone.
      </div>
    </div>,
    document.body
  );
}

/** Skaner kodu sali w aplikacji (dla członków) – działa bez wychodzenia z aplikacji */
export function ScanRoomCode({ onClose }) {
  const navigate = useNavigate();
  const videoRef = useRef(null);
  const doneRef = useRef(false);
  const [err, setErr] = useState('');
  const [hint, setHint] = useState('');

  useEffect(() => {
    if (!videoRef.current) return;
    const s = new QrScanner(
      videoRef.current,
      (res) => {
        if (doneRef.current) return;
        const c = parseCheckinUrl(res.data);
        if (!c) {
          setHint('To nie jest kod sali z Kulturki');
          return;
        }
        doneRef.current = true;
        s.stop();
        onClose();
        navigate(`/obecnosc/${c.meetingId}/${c.w}/${c.code}`);
      },
      { returnDetailedScanResult: true, preferredCamera: 'environment', maxScansPerSecond: 6, highlightScanRegion: false, highlightCodeOutline: false }
    );
    s.start().catch((e) =>
      setErr(String(e).includes('NotAllowed') ? 'Brak zgody na użycie kamery – zezwól w ustawieniach przeglądarki.' : 'Nie udało się uruchomić kamery.')
    );
    return () => {
      s.stop();
      s.destroy();
    };
  }, [navigate, onClose]);

  return (
    <Modal title="Zeskanuj kod z sali" onClose={onClose} width={460}>
      <div className="scanner-box" style={{ maxWidth: 360 }}>
        <video ref={videoRef} muted playsInline />
        {!err && <div className="scanner-frame" />}
        {err && (
          <div className="center" style={{ position: 'absolute', inset: 0, display: 'grid', placeItems: 'center', color: '#fff', padding: 20 }}>
            <div>
              <CameraOff size={36} style={{ margin: '0 auto 8px' }} />
              <p className="small">{err}</p>
            </div>
          </div>
        )}
      </div>
      <p className="small muted center" style={{ marginTop: 12 }}>
        {hint || 'Skieruj aparat na kod QR wyświetlany na sali przez osobę sprawdzającą obecność.'}
      </p>
    </Modal>
  );
}
