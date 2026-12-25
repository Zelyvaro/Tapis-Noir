// Application Windows de Tapis Noir : une fenêtre autour de la version navigateur (dossier web/).
const { app, BrowserWindow, ipcMain, protocol, net, shell, Menu, Tray, session } = require('electron');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { pathToFileURL } = require('url');
const { autoUpdater } = require('electron-updater');

const WEB = path.join(__dirname, 'web');
const HOME = 'app://cardchaos/';
const AUTH_PAGE = 'https://zelyvaro.github.io/Tapis-Noir/auth.html';
// Essais : un dossier de données à part laisse tranquille le jeu installé.
// Le dossier de données garde l'ancien nom : profils et réglages suivent après le changement de nom.
app.setPath('userData', process.env.CARDCHAOS_DATA ? path.resolve(process.env.CARDCHAOS_DATA) : path.join(app.getPath('appData'), 'CARD CHAOS'));
app.setAppUserModelId('com.primesyntax.cardchaos');
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
protocol.registerSchemesAsPrivileged([{ scheme: 'app', privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true, stream: true } }]);

let win = null, update = { status: 'uptodate' }, flow = null, tray = null, quitting = false;
// Fermer la fenêtre la cache : le jeu reste dans la zone de notification pour prévenir le joueur.
let keep = true;
const hidden = process.argv.includes('--hidden');

function front() {
  if (!win || win.isDestroyed()) return;
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
}

/* ---------- Mises à jour : releases GitHub ---------- */
function say(state) {
  update = { ...update, ...state };
  if (win && !win.isDestroyed()) win.webContents.send('update', update);
}
function check() {
  if (update.status === 'ready' || update.status === 'downloading') return say({});
  if (!app.isPackaged) return say({ status: 'uptodate' });
  autoUpdater.checkForUpdates().catch(() => {});
}
function setupUpdater() {
  autoUpdater.autoInstallOnAppQuit = true;
  autoUpdater.on('checking-for-update', () => say({ status: 'checking' }));
  autoUpdater.on('update-available', i => say({ status: 'downloading', version: i.version, percent: 0 }));
  autoUpdater.on('update-not-available', () => say({ status: 'uptodate' }));
  autoUpdater.on('download-progress', p => say({ status: 'downloading', percent: Math.round(p.percent) }));
  autoUpdater.on('update-downloaded', i => say({ status: 'ready', version: i.version }));
  autoUpdater.on('error', () => say({ status: 'error' }));
  setInterval(check, 4 * 60 * 60 * 1000);
}

/* ---------- Google ----------
   Google refuse les fenêtres intégrées : la page s'ouvre dans le navigateur du joueur,
   qui rend le jeton à un petit serveur local, le temps de la connexion. */
function endFlow(error) {
  const f = flow;
  flow = null;
  if (!f) return;
  clearTimeout(f.timer);
  setTimeout(() => f.srv.close(), 800);
  if (error) f.reject(new Error(error));
}
function page(ok, en) {
  const t = ok ? (en ? 'Connected' : 'Connecté') : (en ? 'Sign-in failed' : 'La connexion a échoué');
  return `<!doctype html><meta charset="utf-8"><title>Tapis Noir</title><body style="margin:0;height:100vh;display:grid;place-items:center;background:#080b14;color:#fff;font:700 28px Segoe UI,system-ui,sans-serif">${t}<script>${ok ? 'setTimeout(function(){window.close()},900)' : ''}</script></body>`;
}
function google(lang) {
  endFlow('cancelled');
  const en = lang === 'en', state = crypto.randomBytes(16).toString('hex');
  return new Promise((resolve, reject) => {
    const srv = http.createServer((req, res) => {
      const u = new URL(req.url, 'http://127.0.0.1');
      if (u.pathname !== '/cb') { res.writeHead(404); res.end(); return; }
      const id = u.searchParams.get('id') || '';
      const ok = u.searchParams.get('state') === state && id.length > 0 && id.length < 8000;
      res.writeHead(ok ? 200 : 400, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' });
      res.end(page(ok, en));
      if (!ok || !flow || flow.srv !== srv) return;
      endFlow();
      resolve(id);
      front();
    });
    srv.on('error', () => reject(new Error('network')));
    srv.listen(0, '127.0.0.1', () => {
      flow = { srv, reject, timer: setTimeout(() => endFlow('cancelled'), 10 * 60 * 1000) };
      shell.openExternal(`${AUTH_PAGE}?port=${srv.address().port}&state=${state}&lang=${en ? 'en' : 'fr'}`);
    });
  });
}

/* ---------- Fenêtre ---------- */
const boundsFile = () => path.join(app.getPath('userData'), 'fenetre.json');
function savedWindow() {
  try {
    const { screen } = require('electron');
    const b = JSON.parse(fs.readFileSync(boundsFile(), 'utf8')), a = screen.getDisplayMatching(b).workArea;
    const seen = b.x < a.x + a.width - 80 && b.x + b.width > a.x + 80 && b.y >= a.y - 10 && b.y < a.y + a.height - 80;
    return seen ? b : {};
  } catch { return {}; }
}
function createWindow() {
  const b = savedWindow();
  win = new BrowserWindow({
    width: b.width || 1440, height: b.height || 860, x: b.x, y: b.y, minWidth: 900, minHeight: 560,
    backgroundColor: '#080b14',
    title: 'Tapis Noir',
    icon: path.join(__dirname, 'build', 'icon.ico'),
    show: false,
    // La partie continue quand la fenêtre est cachée : les autres joueurs en dépendent.
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true, spellcheck: false, backgroundThrottling: false },
  });
  if (b.max) win.maximize();
  win.once('ready-to-show', () => { if (hidden && keep) return; win.show(); if (b.full) win.setFullScreen(true); });
  win.on('close', e => {
    if (keep && !quitting) {
      e.preventDefault();
      if (win.isFullScreen()) win.setFullScreen(false);
      win.hide();
      return;
    }
    try { fs.writeFileSync(boundsFile(), JSON.stringify({ ...win.getNormalBounds(), max: win.isMaximized(), full: win.isFullScreen() })); } catch { /* dossier en lecture seule */ }
  });
  const c = win.webContents;
  c.setWindowOpenHandler(({ url }) => { open(url); return { action: 'deny' }; });
  c.on('will-navigate', (e, url) => { if (!url.startsWith(HOME)) { e.preventDefault(); open(url); } });
  c.on('before-input-event', (e, k) => {
    if (k.type !== 'keyDown') return;
    if (k.key === 'F11' || (k.alt && k.key === 'Enter')) { win.setFullScreen(!win.isFullScreen()); e.preventDefault(); }
    if (!app.isPackaged && k.key === 'F12') c.openDevTools({ mode: 'detach' });
  });
  win.loadURL(HOME + 'index.html');
}
function open(url) { if (/^https:\/\//i.test(url)) shell.openExternal(url); }

/* ---------- Zone de notification ---------- */
function setupTray() {
  tray = new Tray(path.join(__dirname, 'build', 'icon.ico'));
  tray.setToolTip('Tapis Noir');
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: 'Ouvrir Tapis Noir', click: front },
    { type: 'separator' },
    { label: 'Quitter', click: () => { quitting = true; app.quit(); } },
  ]));
  tray.on('click', front);
}
function background(on) {
  keep = on;
  if (app.isPackaged) app.setLoginItemSettings({ openAtLogin: on, args: ['--hidden'] });
}

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on('second-instance', front);
  app.on('window-all-closed', () => app.quit());
  app.on('before-quit', () => { quitting = true; session.defaultSession.flushStorageData(); });
  app.whenReady().then(() => {
    Menu.setApplicationMenu(null);
    protocol.handle('app', req => {
      const file = path.normalize(path.join(WEB, decodeURIComponent(new URL(req.url).pathname).replace(/^\/+/, '') || 'index.html'));
      if (!file.startsWith(WEB + path.sep)) return new Response('', { status: 403 });
      return net.fetch(pathToFileURL(file).toString()).catch(() => new Response('', { status: 404 }));
    });
    const allowed = ['notifications', 'fullscreen', 'clipboard-sanitized-write', 'clipboard-read'];
    session.defaultSession.setPermissionRequestHandler((_c, p, done) => done(allowed.includes(p)));
    ipcMain.handle('google', (_e, lang) => google(lang));
    ipcMain.handle('open', (_e, url) => open(String(url)));
    ipcMain.handle('check', check);
    ipcMain.handle('install', () => {
      if (update.status !== 'ready') return;
      quitting = true;
      session.defaultSession.flushStorageData();
      setImmediate(() => autoUpdater.quitAndInstall(true, true));
    });
    ipcMain.handle('fullscreen', () => win.setFullScreen(!win.isFullScreen()));
    ipcMain.handle('show', front);
    ipcMain.handle('background', (_e, on) => background(!!on));
    if (app.isPackaged) setupUpdater();
    setupTray();
    createWindow();
  });
}
