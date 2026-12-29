'use strict';
const $ = (s) => document.querySelector(s);
const modal = $('#modal');
const icons = {
  library: 'M4 5h4v15H4z M8 3h4v17H8z M15 6l3-1 4 14-3 1z M5 9h2 M9 16h2',
  folders: 'M2 7a2 2 0 012-2h6l2 2h8a2 2 0 012 2v9a2 2 0 01-2 2H4a2 2 0 01-2-2z M2 10h20',
  devices: 'M11 18H4a2 2 0 01-2-2V5h16v3 M6 21h5 M8 18v3 M15 11h7v10h-7z M18 18.5h1',
  connections: 'M7 2v5m5-5v5M5 7h9v2a4.5 4.5 0 01-9 0z M9.5 14v3a4 4 0 008 0v-4a3 3 0 013-3h1',
  lock: 'M5 10h14v11H5z M8 10V7a4 4 0 018 0v3 M12 14v3',
  link: 'M10 14l4-4 M9 8l2-2a5 5 0 017 7l-2 2 M15 16l-2 2a5 5 0 01-7-7l2-2',
  out: 'M10 4H4v16h6 M9 12h12m-5-5 5 5-5 5',
  scan: 'M20 9a8 8 0 00-14-3L3 9m0-6v6h6 M4 15a8 8 0 0014 3l3-3m0 6v-6h-6',
  more: 'M9 5l7 7-7 7',
  back: 'M15 5l-7 7 7 7',
  close: 'M6 6l12 12M18 6L6 18',
  plus: 'M12 5v14M5 12h14',
  search: 'M17 10a7 7 0 11-14 0 7 7 0 0114 0z M15 15l6 6',
  book: 'M4 6a3 3 0 013-3h13v18H7a3 3 0 01-3-3z M4 18a3 3 0 013-3h13 M9 7h6',
  paused: 'M7 5h3v14H7zM14 5h3v14h-3z',
  server: 'M3 4h18v6H3z M3 14h18v6H3z M7 7h1 M7 17h1',
  feed: 'M4 5a15 15 0 0115 15M4 11a9 9 0 019 9M6 19a1 1 0 11-2 0 1 1 0 012 0',
  cloud: 'M6 18a4 4 0 01-.8-8A7 7 0 0119 11a3.6 3.6 0 010 7z',
  download: 'M12 3v12m-5-5 5 5 5-5 M4 16v4h16v-4',
};
const icon = (name) =>
  `<svg aria-hidden="true" class="icon" viewBox="0 0 24 24"><path d="${icons[name]}"/></svg>`;
const tile = (name, cls = '') => `<span class="tile ${cls}">${icon(name)}</span>`;
// All values from libraries, paired devices and remote services are plain text.
const esc = (value) =>
  String(value ?? '').replace(
    /[&<>"']/g,
    (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch],
  );
const tabs = { library: 'Library', folders: 'Folders', connections: 'Connections', devices: 'Devices' };
const scopes = { public: 'Public', private: 'Private', paused: 'Paused' };
const services = {
  komga: ['Komga', 'library', 'Browse a comic server and import books', 'https://komga.example.org'],
  webdav: [
    'WebDAV',
    'cloud',
    'Browse files in a shared web folder',
    'https://cloud.example.org/dav/books/',
  ],
  sftp: ['SFTP', 'server', 'Connect using SSH file transfer', 'sftp://server/books'],
  opds: ['OPDS', 'book', 'Browse a public OPDS 1 catalog', 'https://example.org/opds'],
  feed: [
    'RSS & Atom',
    'feed',
    'Import book attachments from a public feed',
    'https://example.org/feed.xml',
  ],
  qbittorrent: [
    'qBittorrent',
    'download',
    'Check completed downloads on your server',
    'https://downloads.example.org',
  ],
};
const btn = (action, label, cls = 'secondary', data = '', symbol = '') =>
  `<button type="button" class="${cls}" data-do="${action}" data-value="${esc(data)}">${symbol ? icon(symbol) : ''}${esc(label)}</button>`;
const badge = (mode) =>
  `<span class="pill ${mode}">${mode === 'private' ? icon('lock') : ''}${scopes[mode]}</span>`;
const fmt = (n) => n.toLocaleString();
const count = (n) => fmt(n) + (n === 1 ? ' book' : ' books');
const time = (t) =>
  t
    ? new Date(t).toLocaleString(undefined, {
        month: 'short',
        day: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
      })
    : 'Never';
const empty = (symbol, title, body, action = '') =>
  `<div class="panel empty">${tile(symbol)}<h2>${esc(title)}</h2><p>${esc(body)}</p>${action}</div>`;
const initial = () => ({
  tab: 'library',
  scope: 'public',
  folder: null,
  mode: matchMedia('(max-width: 1180px), (pointer: coarse)').matches ? 'series' : 'books',
  series: null,
  tree: null,
  scroll: {},
  sources: {},
  search: '',
  page: 0,
});
let view = initial(),
  state,
  token = '',
  timer,
  poll,
  delay,
  generation = 0,
  serial = 0,
  pairing = false,
  importTimer,
  browserLink = null;
let cardsOnPage = [],
  currentSource,
  remote,
  toastTimer,
  selected,
  idleUntil,
  activeFetch;
const nav = $('nav');
nav.innerHTML = Object.entries(tabs)
  .map(([key, label]) => btn('tab', label, '', key, key))
  .join('');
document.querySelectorAll('[data-icon]').forEach((el) => {
  el.parentElement.setAttribute('aria-label', el.parentElement.textContent.trim());
  el.outerHTML = icon(el.dataset.icon);
});

function toast(text) {
  clearTimeout(toastTimer);
  $('#toast').textContent = text;
  $('#toast').hidden = false;
  toastTimer = setTimeout(() => ($('#toast').hidden = true), 4000);
}
function failed(error) {
  if (error.name === 'AbortError') return;
  const target = !token ? '#loginError' : modal.open ? '#dialogError' : '#problem';
  $(target).textContent = error.message;
}
function run(fn) {
  Promise.resolve().then(fn).catch(failed);
}
function reset(message = '') {
  token = '';
  serial++;
  browserLink = null;
  pairing = false;
  clearInterval(timer);
  clearTimeout(importTimer);
  clearTimeout(delay);
  clearTimeout(poll);
  activeFetch?.abort();
  modal.close();
  modal.replaceChildren();
  $('#content').replaceChildren();
  $('#tools').replaceChildren();
  $('#problem').textContent = '';
  $('#app').hidden = true;
  $('#gate').hidden = false;
  $('#toast').hidden = true;
  $('#loginError').textContent = message;
  $('#code').value = '';
  view = initial();
  cardsOnPage = [];
  state = remote = currentSource = selected = null;
}
async function api(action, args = {}, signal) {
  const sent = token;
  const response = await fetch('/api/' + action, {
    method: 'POST',
    mode: 'same-origin',
    credentials: 'omit',
    cache: 'no-store',
    redirect: 'error',
    keepalive: action === 'logout',
    headers: {
      'Content-Type': 'application/json',
      'X-ManaServer': '1',
      ...(token ? { Authorization: 'Bearer ' + token } : {}),
    },
    body: JSON.stringify(args),
    signal,
  });
  if (sent !== token) throw new DOMException('Session ended', 'AbortError');
  if (response.ok && action === 'cover') return response.blob();
  const reply = await response.json();
  if (sent !== token) throw new DOMException('Session ended', 'AbortError');
  if (!response.ok) {
    if (response.status === 401 && sent) reset(reply.error);
    throw new Error(reply.error || 'The server did not complete the request.');
  }
  if (action !== 'linkStatus' && action !== 'cover' && action !== 'session' && action !== 'imports')
    idleUntil = Date.now() + 30 * 60 * 1000;
  return reply;
}
function signOut(message = '') {
  if (token) api('logout').catch(() => {});
  reset(message);
}
function checkIdle() {
  if (!token) return;
  if (Date.now() >= idleUntil) return signOut('Your session expired. Sign in to continue.');
  if (document.hidden) return;
  const seen = state;
  const devices = view.tab === 'devices' && !modal.open;
  api('session', { devices, revision: seen?.revision })
    .then((fresh) => {
      if (!fresh.devices || state !== seen || view.tab !== 'devices' || modal.open) return;
      state = fresh;
      render();
    })
    .catch(() => {});
}
window.addEventListener('pagehide', () => signOut());
document.addEventListener('visibilitychange', checkIdle);
$('#signin').onsubmit = async (event) => {
  event.preventDefault();
  const button = $('#signin button');
  button.disabled = true;
  try {
    const code = $('#code').value;
    $('#code').value = '';
    $('#loginError').textContent = '';
    const session = await api('login', { code });
    token = session.token;
    timer = setInterval(checkIdle, 15000);
    $('#gate').hidden = true;
    $('#app').hidden = false;
    await refresh();
  } catch (e) {
    failed(e);
  } finally {
    button.disabled = false;
  }
};
function dialog(title, body) {
  modal.innerHTML = `<div class="modalhead"><h2 id="dialogTitle">${esc(title)}</h2>
    <button type="button" class="iconbtn" data-do="close" aria-label="Close">${icon('close')}</button></div>
    <div class="body">${body}<div class="error" id="dialogError" role="alert"></div></div>`;
  if (!modal.open) modal.showModal();
  modal.scrollTop = 0;
}
function closeDialog() {
  clearTimeout(poll);
  if (browserLink !== null) {
    api('cancelLink', { issue: browserLink }).catch(() => {});
    browserLink = null;
  }
  if (pairing) {
    pairing = false;
    api('cancel').catch(() => {});
  }
  modal.close();
  modal.replaceChildren();
  currentSource = remote = selected = null;
}
modal.oncancel = (e) => {
  e.preventDefault();
  closeDialog();
};
function submit(label) {
  return `<button type="submit" class="primary">${esc(label)}</button>`;
}
function editor(task, content, label, extra = '') {
  return `<form data-task="${task}" autocomplete="off">${content}<div class="foot">${extra}${btn('close', 'Cancel', '')}${submit(label)}</div></form>`;
}
function field(label, name, value = '', options = '') {
  return `<label>${esc(label)}<input name="${name}" autocomplete="off" value="${esc(value)}" ${options}></label>`;
}
function choice(type, name, value, checked, label, desc, disabled = false) {
  return `<label class="choice"><input type="${type}" name="${name}" value="${esc(value)}" ${checked ? 'checked' : ''} ${disabled ? 'disabled' : ''}><span>${esc(label)}<small>${esc(desc)}</small></span></label>`;
}
async function refresh(onTabChange = false) {
  const seq = ++serial;
  try {
    const data = await api('status');
    if (seq === serial) {
      if (
        onTabChange &&
        state?.revision === data.revision &&
        !state.scanning &&
        !data.scanning &&
        view.tab !== 'devices'
      )
        return;
      state = data;
      render();
    }
  } catch (e) {
    $('#status').classList.add('off');
    $('#status').textContent = 'Unavailable';
    $('#tools').innerHTML = btn('refresh', 'Retry');
    throw e;
  }
}
function render() {
  if (!state || !token) return;
  generation++;
  activeFetch?.abort();
  clearTimeout(delay);
  for (const el of nav.children) {
    if (el.dataset.value === view.tab) el.setAttribute('aria-current', 'page');
    else el.removeAttribute('aria-current');
  }
  $('#title').textContent = tabs[view.tab];
  $('#status').classList.remove('off');
  $('#status').textContent = 'Server online';
  $('#problem').textContent = '';
  const scan = btn('scan', state.scanning ? 'Scanning…' : 'Scan library', 'primary', '', 'scan');
  $('#tools').innerHTML =
    view.tab === 'devices'
      ? state.openPairing
        ? '<span class="pill public">Open pairing</span>'
        : btn('pair', 'Pair reader', 'primary', '', 'plus')
      : view.tab === 'connections'
        ? btn('refresh', 'Refresh', 'secondary', '', 'scan')
        : scan;
  $('#content').innerHTML = { library, folders, devices, connections }[view.tab]();
  if (view.tab === 'connections') run(checkOllama);
  if (view.tab === 'library') run(() => showBooks(view.scroll.library));
  if (state.scanning)
    setTimeout(() => {
      if (token && !modal.open) run(refresh);
    }, 1700);
}
function switchTab(tab) {
  $('#toast').hidden = true;
  view.scroll[view.tab] = window.scrollY;
  view.tab = tab;
  render();
  window.scrollTo(0, view.scroll[tab] || 0);
  run(() => refresh(true));
}
function library() {
  const folder = state.folders.find((f) => f.path === view.folder);
  const totals = folder || {
    public: state.public,
    private: state.private,
    paused: state.total - state.public - state.private,
  };
  const symbols = { public: 'library', private: 'lock', paused: 'paused' };
  const filters = Object.entries(scopes)
    .map(
      ([
        key,
        label,
      ]) => `<button type="button" data-do="scope" data-value="${key}" aria-pressed="${view.scope === key}">
    ${tile(symbols[key], key)}<span><span class="num">${fmt(totals[key])}</span><small>${label} books</small></span></button>`,
    )
    .join('');
  const modes = [
    ['series', 'Series'],
    ['books', 'Books'],
  ]
    .map(
      ([key, name]) =>
        `<button data-do="mode" data-value="${key}" aria-pressed="${view.mode === key}">${name}</button>`,
    )
    .join('');
  const title = view.series
    ? esc(view.series.name)
    : view.mode === 'series'
      ? 'Your series'
      : 'Your books';
  return `${view.folder ? btn('clearFolder', 'Folder · ' + displayPath(view.folder), 'secondary folder-filter', '', 'close') : ''}
    <div class="metrics" role="group" aria-label="Book visibility">${filters}</div>
    <div class="bar library-head">
    ${view.series ? btn('allSeries', 'Back to series', 'secondary', '', 'back') : `<div class="tabs view-mode" aria-label="Library view">${modes}</div>`}
    <div class="search">${icon('search')}<input type="search" id="query" aria-label="Search books or series" placeholder="Search books or series" value="${esc(view.search)}"></div></div>
    <div class="section list-head"><div><h2>${title}</h2><small id="resultCount"></small></div><small>Last scan · ${esc(time(state.lastScan))}${state.skipped ? ' · ' + state.skipped + ' skipped' : ''}</small></div>
    <div id="results" aria-live="polite"></div>`;
}
function displayPath(path) {
  const parts = path.split('/');
  parts[0] = state.folders.find((f) => f.path === parts[0])?.name || parts[0];
  return parts.join(' / ');
}
async function showBooks(scroll = 0) {
  const seq = ++generation;
  activeFetch?.abort();
  activeFetch = new AbortController();
  const signal = activeFetch.signal;
  const { folder, scope, page, search } = view;
  const group = view.mode === 'series' && !view.series;
  const result = await api(
    'books',
    { folder, scope, page, search, group, series: view.series?.key },
    signal,
  );
  if (seq !== generation || !token) return;
  cardsOnPage = result.items;
  $('#resultCount').textContent = group ? fmt(result.count) + ' series' : count(result.count);
  if (!result.count) {
    const filtered = search || folder || view.series;
    $('#results').innerHTML = empty(
      scope === 'private' ? 'lock' : 'library',
      filtered ? 'No matches' : 'No ' + scopes[scope].toLowerCase() + ' books',
      filtered
        ? 'Try a different search or clear the folder filter.'
        : scope === 'public'
          ? 'Mount a library directory or import a book from Connections.'
          : 'Change a folder’s access to include books here.',
      filtered ? btn('clear', 'Clear filters') : btn('tab', 'Manage folders', 'secondary', 'folders'),
    );
    return;
  }
  if (result.items.length === 0) {
    view.page = 0;
    return showBooks();
  }
  const cards = result.items
    .map((b, index) => {
      const title = group ? b.series : b.name;
      const caption = group ? count(b.volumes) : displayPath(b.folder);
      const tone = Array.from(b.series).reduce((n, c) => (n * 31 + c.codePointAt(0)) % 5, 0);
      const initials = b.series
        .split(/\s+/)
        .slice(0, 2)
        .map((word) => Array.from(word)[0] || '')
        .join('')
        .toUpperCase();
      return `<button type="button" class="book" data-do="${group ? 'series' : 'details'}" data-value="${index}">
      <span class="cover tone-${tone}" id="art${index}" aria-hidden="true"><b>${esc(initials)}</b><span>${group ? 'Series' : esc(b.name.split('.').pop().toUpperCase())}</span></span>
      <span class="name" title="${esc(title)}">${esc(title)}</span>
      <small title="${esc(caption)}">${esc(caption)}</small>
    </button>`;
    })
    .join('');
  $('#results').innerHTML = `<div class="books">${cards}</div>
    <div class="foot">${page ? btn('page', 'Previous', 'secondary', page - 1, 'back') : ''}
    ${result.count > (page + 1) * 36 ? btn('page', 'Next', 'secondary', page + 1, 'more') : ''}</div>`;
  if (scroll) window.scrollTo(0, scroll);
  delete view.scroll.library;
  // Two requests at a time keep previews from starving a reader transfer.
  let next = 0;
  async function load() {
    while (next < result.items.length && !signal.aborted) {
      const i = next++,
        book = result.items[i];
      if (!book.preview) continue;
      try {
        const blob = await api('cover', { id: book.id }, signal);
        if (seq !== generation || !token) return;
        const img = new Image();
        img.alt = '';
        img.src = URL.createObjectURL(blob);
        img.onload = img.onerror = () => URL.revokeObjectURL(img.src);
        $('#art' + i).replaceChildren(img);
      } catch (_) {
        /* Fallback tile remains visible. */
      }
    }
  }
  await Promise.all([load(), load()]);
}
$('#content').addEventListener('input', (event) => {
  if (event.target.id !== 'query') return;
  delete view.scroll.library;
  view.search = event.target.value;
  view.page = 0;
  clearTimeout(delay);
  delay = setTimeout(() => run(showBooks), 200);
});

function bookDetails(index) {
  const book = cardsOnPage[index];
  if (!book) return;
  const size =
    book.size >= 1048576
      ? (book.size / 1048576).toFixed(1) + ' MB'
      : Math.ceil(book.size / 1024) + ' KB';
  const loc = displayPath(book.folder);
  dialog(
    'Book details',
    `<div class="summary"><b>${esc(book.series)}${book.issue ? ' · ' + esc(book.issue) : ''}</b>${badge(book.scope)}</div>
    <p>${esc(book.name)}<br><small>${size}</small></p>
    <div><small>Folder</small><b>${esc(loc)}</b></div>
    <div class="foot">${btn('locate', 'Show folder', 'secondary', book.folder, 'folders')}${btn('editFolder', 'Folder access', 'primary', book.folder, 'lock')}</div>`,
  );
}
function folders() {
  const current = state.folders.find((f) => f.path === view.tree);
  if (!current) view.tree = null;
  const parents = [];
  for (let node = current; node; node = state.folders.find((f) => f.path === node.parent))
    parents.unshift(node);
  const entries = state.folders.filter((f) => f.parent === view.tree);
  function row(f) {
    const details = [count(f.total)];
    if (f.children) details.push(f.children + ' subfolder' + (f.children === 1 ? '' : 's'));
    if (f.private && f.scope === 'public') details.push(f.private + ' private');
    if (f.paused && f.scope !== 'paused') details.push(f.paused + ' paused');
    const open = f.children ? 'folder' : 'folderBooks';
    return `<div class="row">${tile(f.scope === 'private' ? 'lock' : 'folders', f.scope)}
      <button data-do="${open}" data-value="${esc(f.path)}" class="grow"><strong>${esc(f.name)}</strong>
      <span class="sub">${esc(details.join(' · '))}</span></button>
      <div class="actions">${badge(f.scope)}${btn('editFolder', 'Access', 'secondary', f.path)}</div></div>`;
  }
  return `<p class="intro">Choose which folders your readers can access. Changes apply to subfolders and future books. Originals stay in place.</p>
    <div class="bar"><div class="crumbs">${current ? btn('folder', 'All folders', '') : '<b>All folders</b>'}
      ${parents.map((n) => icon('more') + (n === current ? `<b>${esc(n.name)}</b>` : btn('folder', n.name, '', n.path))).join('')}</div>
      ${btn('newFolder', 'New folder', 'secondary', '', 'plus')}</div>
    ${current ? `<div class="bar">${btn('folderBooks', 'View books', 'secondary', current.path, 'library')}${btn('editFolder', 'Folder access', 'secondary', current.path, 'lock')}</div>` : ''}
    ${entries.length ? `<div class="panel">${entries.map(row).join('')}</div>` : `<p class="notice">${count(current?.total || 0)} in this folder. No subfolders.</p>`}
    <details class="hint"><summary>How do I add a folder?</summary>
      <p>Make a subfolder in the mounted library on your Linux host, then select Scan library. New subfolders inherit their parent’s access. To keep new private books off the public shelf, set access on an empty folder before filling it or use the separate private mount.</p>
      <p>Use the private Compose file for a dedicated private library. Use New folder for downloads from Connections.</p></details>`;
}
function newFolder() {
  const active = (root, scope) => state.folders.find((f) => f.path === root)?.scope === scope;
  const fields =
    field('Folder name', 'name', '', 'required maxlength="80"') +
    choice(
      'radio',
      'root',
      'private',
      active('private-downloads', 'private'),
      'Private downloads',
      'Only readers with private delivery can receive these books.',
      !active('private-downloads', 'private'),
    ) +
    choice(
      'radio',
      'root',
      'public',
      false,
      'Downloads',
      'Available to all active paired readers.',
      !active('downloads', 'public'),
    );
  dialog(
    'New download folder',
    '<p>Create a folder on the server for books you import from Connections. Mounted libraries stay read-only.</p>' +
      editor('createFolder', fields, 'Create folder'),
  );
}
function editFolder(path) {
  const f = state.folders.find((n) => n.path === path);
  selected = { ...f, revision: state.revision };
  const text = {
    public: 'Show in the library of every active paired reader.',
    private: 'Deliver only to readers that have private delivery enabled on both ends.',
    paused: 'Stop delivery to every reader, including private delivery.',
  };
  const choices = Object.entries(scopes)
    .map(([key, name]) =>
      choice(
        'radio',
        'scope',
        key,
        key === f.scope,
        name,
        text[key],
        f.inherited === 'paused' || (key === 'public' && f.inherited === 'private'),
      ),
    )
    .join('');
  const disabled = f.inherited === 'paused';
  const recipients = state.devices.filter(
    (d) =>
      d.private &&
      !d.paused &&
      (!d.privateFolders ||
        d.privateFolders.some(
          (key) =>
            state.folders.find((node) => node.path === key)?.scope === 'private' &&
            (path === key || path.startsWith(key + '/')),
        )),
  );
  const sharing =
    f.scope === 'private'
      ? `<p class="notice">${recipients.length ? 'Private delivery allowed for ' + esc(recipients.map((r) => r.name).join(', ')) : 'No readers have private delivery for this folder.'} Subfolders can have separate permissions.</p>`
      : '';
  dialog(
    'Folder access',
    `<div><b>${esc(displayPath(path))}</b><small>${count(f.total)} including subfolders</small></div>
    ${f.inherited !== 'public' ? `<p class="notice">${disabled ? 'Resume the parent folder to change this setting.' : 'This folder inherits private access. Its contents cannot be shared publicly.'}</p>` : ''}
    ${sharing}
    ${disabled ? btn('close', 'Close') : editor('folder', choices + '<p class="warn">Removing access stops future transfers. Copies already downloaded stay on each device.</p>', 'Save access')}`,
  );
}
function devices() {
  const rows = state.devices
    .map(
      (d) => `<div class="row">${tile('devices', 'devices')}
    <div class="grow"><strong>${esc(d.name)}</strong><span class="sub">${esc(d.id.slice(0, 6).toUpperCase())} · Last seen ${esc(time(d.lastSeen))}</span></div>
    <div class="actions"><span class="pill ${d.paused ? 'paused' : d.private ? 'private' : 'public'}">${d.paused ? 'Paused' : d.private ? (d.privateFolders ? 'Selected private folders' : 'Public + private') : 'Public only'}</span>
    ${btn('editDevice', 'Manage', 'secondary', d.id)}</div></div>`,
    )
    .join('');
  const browsers = state.browsers
    .map(
      (b) => `<div class="row">
    ${tile('link')}
    <div class="grow"><strong>${esc(b.label)}</strong>
    <span class="sub">Signed in ${esc(time(b.created))}${b.current ? '' : ' · Last active ' + esc(time(b.last))}</span></div>
    ${b.current ? '<span class="pill public">This browser</span>' : btn('askEnd', 'Sign out', 'secondary', b.id)}
    </div>`,
    )
    .join('');
  const open = state.openPairing;
  return `<p class="intro">New readers can browse public books and sync reading progress. Manage private access for each reader separately.</p>
    <div class="panel"><div class="row pairing-access">
      ${tile(open ? 'link' : 'lock', 'devices')}
      <div class="grow"><strong>${open ? 'Open pairing' : 'Approval required'}</strong>
      <span class="sub">${open ? 'Readers on this network can join without a QR code or approval.' : 'Approve each new reader, or allow instant pairing on a trusted home network.'}</span></div>
      <div class="actions">${open ? btn('closePairing', 'Require approval') : btn('askOpen', 'Open pairing')}</div>
    </div></div>
    ${rows ? `<div class="panel">${rows}</div>` : empty('devices', 'No readers paired', open ? 'In Mana Reader, tap Mana Server and choose this server or enter the reader address below.' : 'Choose Pair reader and open Wi-Fi sync in the Mana Reader app.')}
    <div class="bar"><small>${state.endpoint ? 'Reader address · ' + esc(state.endpoint) : 'Reader port · ' + state.readerPort}</small>${btn('refresh', 'Refresh', '', '', 'scan')}</div>
    <div class="section"><h2>Browser sessions</h2>${btn('link', 'Link browser', 'secondary', '', 'link')}</div>
    <p class="hint">These browsers can manage all folders, including private books. Sign out any browser you no longer use.</p>
    <div class="panel">${browsers}</div>`;
}
async function linkBrowser() {
  const { code, issue, seconds } = await api('link');
  browserLink = issue;
  dialog(
    'Link browser',
    `<p>Open this address on a trusted PC or tablet.</p><code>${esc(location.origin)}</code>
    <div class="paircode">${esc(code.match(/.{4}/g).join(' '))}</div>
    <p class="warn">This code grants full administrator access, including private folders. Closing this dialog cancels the code.</p>
    <div class="bar"><b id="remaining"></b>${btn('close', 'Cancel code', 'secondary')}</div>`,
  );
  const deadline = Date.now() + seconds * 1000;
  let nextCheck = Date.now() + 3000;
  async function tick() {
    if (browserLink !== issue) return;
    const remaining = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
    $('#remaining').textContent =
      'Expires in ' + Math.floor(remaining / 60) + ':' + String(remaining % 60).padStart(2, '0');
    if (!remaining || Date.now() >= nextCheck) {
      let status;
      try {
        status = await api('linkStatus', { issue });
      } catch (e) {
        if (browserLink === issue) closeDialog();
        throw e;
      }
      if (browserLink !== issue) return;
      if (!remaining || !status.seconds) {
        closeDialog();
        toast('Code used or expired.');
        if (view.tab === 'devices') await refresh();
        return;
      }
      nextCheck = Date.now() + 3000;
    }
    poll = setTimeout(() => run(tick), 1000);
  }
  await tick();
}

function folderPicker(d) {
  const existing = new Set(d.privateFolders || []);
  const choices = state.folders.filter((f) => f.scope === 'private' || existing.has(f.path));
  const available = new Set(choices.map((f) => f.path));
  const all = d.private && !d.privateFolders;
  const folderChoices = choices
    .map((f) =>
      choice(
        'checkbox',
        'privateFolder',
        f.path,
        existing.has(f.path),
        displayPath(f.path),
        f.scope === 'private'
          ? count(f.private) + ' including subfolders'
          : 'Inactive until private access resumes',
      ),
    )
    .join('');
  const missing = [...existing]
    .filter((path) => !available.has(path))
    .map((path) =>
      choice(
        'checkbox',
        'privateFolder',
        path,
        true,
        displayPath(path),
        'Unavailable · Uncheck to remove this permission',
      ),
    )
    .join('');
  return `<div id="grant">
    <div class="tabs" role="group" aria-label="Private delivery scope">
      <button type="button" data-do="delivery" data-value="selected" aria-pressed="${!all}">Choose folders</button>
      <button type="button" data-do="delivery" data-value="all" aria-pressed="${!!all}">All private</button>
    </div>
    <div id="restricted">
      <small>Choose one or more folders. Each includes its current and future subfolders.</small>
      ${choices.length > 5 ? '<input id="grantSearch" type="search" placeholder="Find a private folder" aria-label="Find a private folder">' : ''}
      <div class="folder-picks">${folderChoices + missing || '<p>No private folders available.</p>'}</div>
      <small id="picked" aria-live="polite"></small>
    </div>
    <p class="warn" id="unrestricted">This reader can receive every current and future private book on the server.</p>
  </div>`;
}
function updatePicker() {
  const grant = $('#grant');
  if (!grant) return;
  const enabled = modal.querySelector('[name=private]').checked;
  const all =
    modal.querySelector('[data-do=delivery][data-value=all]').getAttribute('aria-pressed') === 'true';
  grant.hidden = !enabled;
  $('#restricted').hidden = all;
  $('#unrestricted').hidden = !all;
  const selected = modal.querySelectorAll('[name=privateFolder]:checked').length;
  $('#picked').textContent = selected + (selected === 1 ? ' folder selected' : ' folders selected');
  const query = ($('#grantSearch')?.value || '').toLowerCase();
  for (const item of modal.querySelectorAll('.folder-picks label'))
    item.hidden = !item.textContent.toLowerCase().includes(query);
}
function editDevice(id) {
  const d = state.devices.find((device) => device.id === id);
  selected = { ...d, revision: state.revision };
  const fields =
    field('Reader name', 'name', d.name, 'required maxlength="80"') +
    choice(
      'checkbox',
      'private',
      'yes',
      d.private,
      'Allow private delivery',
      'Set a PIN and enable private delivery in Mana Reader too.',
    ) +
    folderPicker(d) +
    choice(
      'checkbox',
      'paused',
      'yes',
      d.paused,
      'Pause access',
      'Stop all transfers and progress sync until you resume.',
    ) +
    `<details><summary>Reader identity</summary><code>${esc(id)}</code></details>`;
  dialog('Manage reader', editor('device', fields, 'Save', btn('forget', 'Forget reader', 'danger')));
  updatePicker();
}
function askForget() {
  dialog(
    'Forget reader?',
    `<p>${esc(selected.name)} will need to pair again. Downloaded books stay on the device.</p>
    ${state.openPairing ? '<p class="warn">This reader can rejoin for public books while Open pairing is on. To keep it disconnected, pause access instead.</p>' : ''}
    <div class="foot">${btn('editDevice', 'Back', '', selected.id)}${btn('remove', 'Forget reader', 'primary danger', selected.id)}</div>`,
  );
}
async function pair() {
  const intro = await api('pair');
  pairing = true;
  const address = intro.endpoint || 'the Linux host’s LAN IP and port ' + state.readerPort;
  dialog(
    'Pair a reader',
    `<p>In Mana Reader, open <b>Library settings → Wi-Fi sync</b>.</p>
    ${intro.qr ? '<canvas id="qr" role="img" aria-label="Pairing code"></canvas><p>Scan with Mana Reader or enter the address manually.</p>' : '<p>Choose <b>Enter server address manually</b>. For a QR code, open this console using the server’s LAN IP.</p>'}
    <code>${esc(address)}</code>
    <div class="bar"><b id="remaining"></b>${btn('close', 'Cancel')}</div>`,
  );
  if (intro.qr) {
    const canvas = $('#qr'),
      n = intro.qr.length;
    canvas.width = canvas.height = (n + 8) * 6;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = 'white';
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.fillStyle = '#04192f';
    intro.qr.forEach((row, y) =>
      [...row].forEach((v, x) => {
        if (v === '1') ctx.fillRect((x + 4) * 6, (y + 4) * 6, 6, 6);
      }),
    );
  }
  async function tick(result) {
    if (!pairing) return;
    if (!result.active) {
      closeDialog();
      toast('Pairing window closed.');
      return;
    }
    const req = result.request;
    if (req && !selected) {
      selected = req;
      const short = req.id.slice(0, 6).toUpperCase();
      const message = req.comparison
        ? `<p>Compare the full code with Mana Reader. Approve only if both match.</p><div class="paircode">${esc(req.comparison)}</div>`
        : `<p>${esc(req.name)} scanned your QR code. Confirm the reader ID matches your device.</p>`;
      dialog(
        'Allow this reader?',
        message +
          `<b>Reader ID · ${esc(short)}</b>` +
          editor(
            'approve',
            field('Reader name', 'name', req.name || 'Reader ' + short, 'required maxlength="80"') +
              '<p class="notice">Allow access to public books and shared progress. Manage private access separately after pairing.</p><small id="remaining"></small>',
            'Allow reader',
          ),
      );
    }
    $('#remaining').textContent =
      'Expires in ' +
      Math.floor(result.seconds / 60) +
      ':' +
      String(result.seconds % 60).padStart(2, '0');
    poll = setTimeout(
      () =>
        run(async () => {
          const next = await api('pending');
          await tick(next);
        }),
      1100,
    );
  }
  await tick(intro);
}
async function checkOllama() {
  const label = $('#ollama-status');
  const { models } = await api('ollama');
  if (!label?.isConnected) return;
  label.textContent = models === null
    ? 'Unavailable · Check the Ollama container'
    : models === 0
      ? 'Connected · No models installed'
      : `Connected · ${fmt(models)} local model${models === 1 ? '' : 's'}`;
}
function connections() {
  const rows = Object.entries(services)
    .map(([key, [title, symbol, description]]) => {
      const connected = state.connections.find((s) => s.kind === key);
      return `<div class="row">${tile(symbol)}<div class="grow"><strong>${title}</strong>
      <span class="sub">${connected ? 'Connected · ' + esc(connected.host) : description}</span></div>
      ${btn(connected ? 'browse' : 'connect', connected ? 'Browse' : 'Connect', 'secondary', key)}</div>`;
    })
    .join('');
  return `<p class="intro">Browse and import books from your services. Import connections last until you disconnect, sign out or the session expires.</p>
    <div id="imports">${importStatus()}</div><div class="panel">${rows}
      <div class="row">${tile('server')}<div class="grow"><strong>Ollama</strong>
      <span id="ollama-status" class="sub" role="status">Checking local service…</span></div>
      ${btn('ollama', 'Check')}</div></div>
    <p class="hint">For SMB shares, mount the network folder read-only on your Linux host and include it in the library.</p>`;
}
function connect(key) {
  currentSource = key;
  const [title, , desc, hint] = services[key],
    feed = key === 'feed' || key === 'opds';
  let fields = field(
    'Address',
    'address',
    '',
    `type="url" placeholder="${hint}" autocomplete="off" required maxlength="2048"`,
  );
  if (!feed) {
    fields +=
      field('Username', 'username', '', 'maxlength="200"') +
      field(
        key === 'komga' ? 'Password or API key' : 'Password',
        'password',
        '',
        'type="password" maxlength="2048"',
      );
  }
  if (key === 'sftp')
    fields += field('Server host fingerprint', 'fingerprint', '', 'placeholder="SHA256:…" required');
  const note = feed
    ? 'Use a public HTTPS feed with direct book attachments.'
    : key === 'sftp'
      ? 'Check the server fingerprint with your SFTP administrator.'
      : key === 'komga'
        ? 'Use HTTPS. Leave the username blank for API key sign-in.'
        : 'Use the HTTPS address of the service on your network.';
  dialog(title, `<p>${desc}. ${note}</p>` + editor('connect', fields, 'Connect'));
}
function remoteFilter() {
  if (!currentSource || !remote || !$('#remoteQuery')) return;
  const saved = view.sources[currentSource];
  saved.query = $('#remoteQuery').value;
  const query = saved.query.trim().toLowerCase();
  let hits = 0;
  for (const el of modal.querySelectorAll('[data-entry]')) {
    el.hidden = !remote.items[Number(el.dataset.entry)].name.toLowerCase().includes(query);
    if (!el.hidden) hits++;
  }
  $('#noResults').hidden = !!hits;
  const start = modal.querySelector('[data-do=importSelection]');
  if (start) {
    start.hidden = !saved.picks.size;
    start.textContent = 'Import selected (' + saved.picks.size + ')';
  }
}
modal.addEventListener('input', (event) => {
  if (event.target.id === 'remoteQuery') remoteFilter();
  if (event.target.name !== 'remoteChoice') return;
  const picks = view.sources[currentSource].picks;
  const index = Number(event.target.value);
  if (event.target.checked) {
    if (picks.size >= 50) {
      event.target.checked = false;
      return failed(new Error('Choose up to 50 books at a time.'));
    }
    picks.add(index);
  } else picks.delete(index);
  remoteFilter();
});
async function service(action, params = {}) {
  const key = currentSource;
  const result = await api('connection', { kind: key, action, version: remote?.version, ...params });
  if (action === 'disconnect') {
    delete view.sources[key];
    closeDialog();
    toast('Disconnected');
    await refresh();
    return;
  }
  if (!modal.open || currentSource !== key) {
    await refresh();
    return;
  }
  if (action === 'connect' || view.sources[key]?.version !== result.version) {
    view.sources[key] = { version: result.version, query: '', picks: new Set() };
  }
  remote = result;
  const saved = view.sources[key];
  const qb = key === 'qbittorrent';
  const rows = result.items
    .map((item, i) => {
      const selectable = !qb && !item.folder;
      return `<div class="row" data-entry="${i}">
      ${
        selectable
          ? `<label class="remote-select grow"><input name="remoteChoice" type="checkbox" value="${i}" ${saved.picks.has(i) ? 'checked' : ''}><span>${esc(item.name)}</span></label>`
          : icon(item.folder ? 'folders' : 'download') + `<span class="grow">${esc(item.name)}</span>`
      }
      ${qb ? '' : btn(item.folder ? 'remoteFolder' : 'import', item.folder ? 'Open' : 'Import', 'secondary', i)}
      </div>`;
    })
    .join('');
  const trail = result.trail;
  dialog(
    services[key][0],
    `<div class="summary"><b>${esc(result.host)}</b>${btn('reloadRemote', 'Refresh', '', '', 'scan')}</div>
    ${qb ? '<p>Recent completed downloads. Mount your downloads folder to include these books in the library.</p>' : ''}
    ${trail.length > 1 ? `<div>${btn('remoteBack', 'Back', '', '', 'back')} ${esc(trail.at(-1))}</div>` : ''}
    <input id="remoteQuery" type="search" autocomplete="off" aria-label="Filter this page" placeholder="Filter this page" value="${esc(saved.query)}">
    <div class="panel remote">${rows}<div class="row" id="noResults">No matching books or folders.</div></div>
    ${qb ? '' : btn('importSelection', 'Import selected', 'primary')}
    <div class="foot">${btn('disconnect', 'Disconnect', 'danger')}${result.next ? btn('remoteNext', 'Next page') : ''}${btn('close', 'Done', 'primary')}</div>`,
  );
  remoteFilter();
  if (action === 'connect') await refresh();
}
function importBooks(indices) {
  if (state.import?.running)
    throw new Error('An import is in progress. Check its status in Connections.');
  selected = indices;
  const locations = ['private-downloads', 'downloads'].flatMap((root) =>
    state.folders.filter((f) => (f.path === root || f.parent === root) && f.scope !== 'paused'),
  );
  if (!locations.length) throw new Error('Resume a download folder in Folders to import books.');
  const options = locations
    .map(
      (f) => `<option value="${esc(f.path)}">${esc(displayPath(f.path))} · ${scopes[f.scope]}</option>`,
    )
    .join('');
  const fields = `<label>Save to<select name="destination" required><option value="">Choose a folder</option>${options}</select></label>
    <small>Public books are available to every active reader. Keep this browser signed in until the import finishes.</small>`;
  const label =
    indices.length === 1 ? esc(remote.items[indices[0]].name) : count(indices.length) + ' selected';
  dialog(
    'Import ' + (indices.length === 1 ? 'book' : 'books'),
    `<b>${label}</b>` + editor('download', fields, 'Import', btn('browse', 'Back', '', currentSource)),
  );
}
async function enqueue(destination) {
  const [mount, folder] = destination.split('/');
  const node = state.folders.find((n) => n.path === destination);
  if (!node || node.scope === 'paused') throw new Error('Choose an active download folder.');
  const key = currentSource;
  const job = await api('connection', {
    kind: key,
    action: 'enqueue',
    version: remote.version,
    indices: selected,
    mount,
    folder,
    private: node.scope === 'private',
  });
  view.sources[key].picks.clear();
  state.import = job;
  if (modal.open && currentSource === key) closeDialog();
  render();
  if (job.running) scheduleImportCheck();
  else await refresh();
}
function importStatus() {
  const job = state.import;
  if (!job) return '';
  const saved = job.items.filter((item) => item.status === 'saved').length;
  const done = job.items.filter((item) => !['pending', 'downloading'].includes(item.status)).length;
  const current = job.items.find((item) => item.status === 'downloading');
  const title = job.running
    ? job.stopping
      ? 'Stopping import…'
      : 'Importing books'
    : job.stopping
      ? 'Import stopped'
      : 'Import finished';
  const summary = saved + ' of ' + job.items.length + ' saved';
  const failed = job.items.filter((item) => item.status === 'failed');
  return `<div class="panel import-status">
    <div class="summary"><strong>${title}</strong><small>${summary}</small></div>
    ${job.running ? `<progress value="${done}" max="${job.items.length}" aria-label="Books processed"></progress>` : ''}
    <small>${services[job.kind][0]} → ${esc(displayPath(job.destination))}</small>
    ${current ? `<p>${esc(current.name)} · ${(current.bytes / 1048576).toFixed(1)} MB</p>` : ''}
    ${job.notice ? `<p class="warn">${esc(job.notice)}</p>` : ''}
    ${failed.length ? `<details><summary>${count(failed.length)} skipped</summary>${failed.map((row) => `<p><b>${esc(row.name)}</b><br>${esc(row.error)}</p>`).join('')}</details>` : ''}
    <div class="foot">${job.stopping && job.running ? '' : btn('stopImport', job.running ? 'Stop import' : 'Dismiss', job.running ? 'danger' : 'secondary', job.id)}</div>
    </div>`;
}
function scheduleImportCheck() {
  clearTimeout(importTimer);
  if (!token || !state?.import?.running) return;
  importTimer = setTimeout(() => run(checkImport), 900);
}
async function checkImport() {
  const id = state?.import?.id;
  let job;
  try {
    job = (await api('imports')).import;
  } catch (e) {
    if (token) scheduleImportCheck();
    throw e;
  }
  if (!state || state.import?.id !== id) return;
  state.import = job;
  const box = $('#imports');
  if (box) box.innerHTML = importStatus();
  if (job?.running) scheduleImportCheck();
  else {
    if (!modal.open) await refresh();
    else {
      const status = await api('status');
      if (state) state = status;
    }
    if (view.tab !== 'connections') toast('Import finished. See Connections for details.');
  }
}
async function stopImport(id) {
  clearTimeout(importTimer);
  const result = await api('stopImport', { id });
  state.import = result.import;
  $('#imports').innerHTML = importStatus();
  scheduleImportCheck();
}
async function update(action, args, message) {
  const data = await api(action, args);
  ++serial;
  state = data;
  if (action === 'approve') pairing = false;
  closeDialog();
  render();
  toast(message);
}
async function click(action, value) {
  switch (action) {
    case 'tab':
      switchTab(value);
      break;
    case 'logout':
      signOut();
      break;
    case 'refresh':
      await refresh();
      break;
    case 'ollama':
      await checkOllama();
      break;
    case 'scan':
      await update('scan', {}, 'Scan complete');
      break;
    case 'close':
      closeDialog();
      break;
    case 'mode':
      view.mode = value;
      view.series = null;
      view.page = 0;
      render();
      break;
    case 'series': {
      const b = cardsOnPage[Number(value)];
      if (!b) break;
      view.series = {
        key: b.seriesKey,
        name: b.series,
        page: view.page,
        search: view.search,
        scroll: window.scrollY,
      };
      view.search = '';
      view.page = 0;
      render();
      window.scrollTo(0, 0);
      break;
    }
    case 'allSeries': {
      const parent = view.series;
      view.page = parent.page;
      view.search = parent.search;
      view.scroll.library = parent.scroll;
      view.series = null;
      render();
      break;
    }
    case 'details':
      bookDetails(Number(value));
      break;
    case 'locate':
      closeDialog();
      view.tree = value;
      delete view.scroll.folders;
      switchTab('folders');
      break;
    case 'scope':
      view.scope = value;
      view.series = null;
      view.page = 0;
      render();
      break;
    case 'clear':
      view.series = null;
      view.search = '';
      view.folder = null;
      view.page = 0;
      render();
      break;
    case 'clearFolder':
      view.series = null;
      view.folder = null;
      view.page = 0;
      render();
      break;
    case 'page':
      view.page = Number(value);
      render();
      window.scrollTo(0, 0);
      break;
    case 'folder':
      view.tree = value || null;
      render();
      break;
    case 'folderBooks':
      view.series = null;
      delete view.scroll.library;
      view.folder = value;
      view.scope = state.folders.find((n) => n.path === value).scope;
      view.page = 0;
      view.search = '';
      switchTab('library');
      break;
    case 'newFolder':
      newFolder();
      break;
    case 'editFolder':
      editFolder(value);
      break;
    case 'publish':
      await update(
        'folder',
        { path: selected.path, scope: 'public', revision: selected.revision, confirmPublic: true },
        'Folder access saved',
      );
      break;
    case 'editDevice':
      editDevice(value);
      break;
    case 'forget':
      askForget();
      break;
    case 'remove':
      await update('forget', { id: value, revision: selected.revision }, 'Reader removed');
      break;
    case 'askOpen':
      dialog(
        'Turn on Open pairing?',
        `<p>Use this only on a trusted home network. Anyone who can reach Mana Server on your network can join without approval, download public books and sync reading progress.</p>
        <p>Private access and browser sign-in stay separate. This setting survives restarts. Requiring approval again keeps existing readers paired.</p>
        <div class="foot">${btn('close', 'Cancel', '')}${btn('enablePairing', 'Turn on', 'primary', state.revision)}</div>`,
      );
      break;
    case 'enablePairing':
      await update('openPairing', { enabled: true, revision: Number(value) }, 'Open pairing enabled');
      break;
    case 'closePairing':
      await update('openPairing', { enabled: false, revision: state.revision }, 'New readers require approval');
      break;
    case 'pair':
      await pair();
      break;
    case 'link':
      await linkBrowser();
      break;
    case 'askEnd': {
      const session = state.browsers.find((b) => b.id === Number(value));
      dialog(
        'Sign out this browser?',
        `<p>End the session for <b>${esc(session.label)}</b> signed in ${esc(time(session.created))}? This closes its connections and pairing window. Paired readers keep their access.</p>
        <div class="foot">${btn('close', 'Cancel', '')}${btn('endBrowser', 'Sign out', 'primary danger', value)}</div>`,
      );
      break;
    }
    case 'endBrowser':
      await update('endBrowser', { id: Number(value) }, 'Browser signed out');
      break;
    case 'delivery':
      for (const el of modal.querySelectorAll('[data-do=delivery]'))
        el.setAttribute('aria-pressed', el.dataset.value === value);
      updatePicker();
      break;
    case 'connect':
      connect(value);
      break;
    case 'browse':
      currentSource = value;
      dialog(services[value][0], '<p>Opening service…</p>');
      await service('view');
      break;
    case 'remoteFolder':
      await service('open', { index: Number(value) });
      break;
    case 'remoteNext':
      await service('next');
      break;
    case 'remoteBack':
      await service('back');
      break;
    case 'reloadRemote':
      await service('refresh');
      break;
    case 'disconnect':
      await service('disconnect');
      break;
    case 'stopImport':
      await stopImport(Number(value));
      break;
    case 'importSelection':
      importBooks([...view.sources[currentSource].picks]);
      break;
    case 'import':
      importBooks([Number(value)]);
      break;
  }
}
let busy = false;
async function perform(button, task) {
  if (busy) return;
  busy = true;
  let previous;
  const container = modal.open ? modal : $('#app');
  container.setAttribute('aria-busy', 'true');
  const err = modal.open ? $('#dialogError') : $('#problem');
  err.textContent = '';
  button.disabled = true;
  const feedback = setTimeout(() => {
    if (button.isConnected) {
      previous = [...button.childNodes];
      button.textContent = 'Working…';
    }
  }, 400);
  try {
    await task();
  } catch (e) {
    failed(e);
  } finally {
    clearTimeout(feedback);
    if (button.isConnected) {
      if (previous) button.replaceChildren(...previous);
      button.disabled = false;
    }
    busy = false;
    container.removeAttribute('aria-busy');
  }
}
document.addEventListener('click', (event) => {
  const button = event.target.closest('[data-do]');
  if (!button) return;
  const { do: action, value } = button.dataset;
  if (action === 'logout') {
    signOut();
    return;
  }
  if (action === 'close') {
    closeDialog();
    return;
  }
  perform(button, () => click(action, value));
});
modal.addEventListener('input', updatePicker);
modal.onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  const args = Object.fromEntries(new FormData(form));
  perform(event.submitter || form.querySelector('button[type=submit]'), async () => {
    switch (form.dataset.task) {
      case 'device': {
        const allPrivate =
          modal.querySelector('[data-do=delivery][data-value=all]').getAttribute('aria-pressed') ===
          'true';
        const privateFolders = new FormData(form).getAll('privateFolder');
        if (args.private && !allPrivate && !privateFolders.length)
          throw new Error('Choose a private folder or select All private.');
        await update(
          'device',
          {
            id: selected.id,
            name: args.name,
            revision: selected.revision,
            private: !!args.private,
            allPrivate,
            privateFolders: args.private && !allPrivate ? privateFolders : null,
            paused: !!args.paused,
          },
          'Reader access saved',
        );
        break;
      }
      case 'createFolder': {
        if (!args.root) throw new Error('Choose an available download location.');
        const data = await api('createFolder', { name: args.name, private: args.root === 'private' });
        ++serial;
        state = data;
        view.tree = args.root === 'private' ? 'private-downloads' : 'downloads';
        closeDialog();
        render();
        toast('Folder created');
        break;
      }
      case 'download': {
        await enqueue(args.destination);
        break;
      }
      case 'folder':
        if (args.scope === 'public' && selected.scope !== 'public') {
          dialog(
            'Share this folder publicly?',
            `<b>${esc(displayPath(selected.path))}</b>
            <p class="warn">Every active paired reader will have access to existing and future books in this folder. Subfolders with their own private or paused rules keep those restrictions.</p>
            <p>Already downloaded copies stay on the reader even if you change access later.</p>
            <div class="foot">${btn('editFolder', 'Back', '', selected.path)}${btn('publish', 'Make public', 'primary danger')}</div>`,
          );
          break;
        }
        await update(
          'folder',
          { path: selected.path, scope: args.scope, revision: selected.revision },
          'Folder access saved',
        );
        break;
      case 'approve':
        await update('approve', { id: selected.id, name: args.name }, 'Reader approved');
        break;
      case 'connect':
        if (form.elements.password) form.elements.password.value = '';
        await service('connect', args);
        break;
    }
  });
};
