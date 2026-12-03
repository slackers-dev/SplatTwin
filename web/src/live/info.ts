// Was der Server ueber die Buehne sagt (/api/info): Adressen, Zuschauer, eigener Platz.
import type { Slot } from './protocol';

export interface LiveInfo {
  lan: boolean;
  /** Adressen der Buehne fuer Geraete im WLAN, leer ohne --lan */
  urls: string[];
  viewers: number;
  /** darf senden (dieser Rechner oder eingeloggt) */
  presenter: boolean;
  /** Platz des eingeloggten Presenters, null = frei waehlbar (dieser Rechner) */
  slot: Slot | null;
  /** nur auf diesem Rechner: Adresse fuer den Presenter-Login zum Testen */
  presenterUrl?: string;
}

export const fetchLiveInfo = async (): Promise<LiveInfo> => (await fetch('/api/info')).json() as Promise<LiveInfo>;
