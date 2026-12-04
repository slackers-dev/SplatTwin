// Presenter-Login: nur ueber eine Adresse, die mit present. beginnt (server/access.py). Danach geht es
// zur Regie (Folien umschalten). Getrackt wird in der Mac-App, die sich mit demselben Passwort anmeldet.
import './style.css';
import { byId } from '../../ui/dom';

const form = byId<HTMLFormElement>('form');
const msg = byId('msg');

form.addEventListener('submit', async (e) => {
  e.preventDefault();
  msg.textContent = '';
  const slot = (form.elements.namedItem('slot') as RadioNodeList).value;
  const password = byId<HTMLInputElement>('pw').value;
  try {
    const r = await fetch('/api/login', { method: 'POST', body: JSON.stringify({ slot, password }) });
    const data = (await r.json()) as { error?: string };
    if (!r.ok) {
      msg.textContent = data.error ?? 'Login fehlgeschlagen';
      return;
    }
    location.href = '/control.html';
  } catch {
    msg.textContent = 'Server nicht erreichbar';
  }
});
