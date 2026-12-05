(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const STORAGE_KEY = 'printnow_requests';
  const NAME_KEY = 'printnow_customer_name';
  const MAX_RECENT = 10;
  const MAX_BYTES = 50 * 1024 * 1024;
  const TERMINAL = new Set(['done', 'failed', 'rejected']);
  const STEP_ORDER = ['pending_approval', 'queued', 'printing', 'done'];
  // Side-2 states of a double-sided job count as the "printing" step.
  const SIDE_TWO = new Set(['awaiting_flip', 'backs_queued', 'printing_back']);
  const STATUS_LABEL = {
    pending_approval: 'Waiting for approval', queued: 'Approved & queued', printing: 'Printing',
    awaiting_flip: 'Printing side 2', backs_queued: 'Printing side 2', printing_back: 'Printing side 2',
    done: 'Ready', failed: 'Print issue', rejected: 'Rejected',
  };
  const FIELD_LABEL = { copies: 'Copies', page_range: 'Pages', color_mode: 'Color', paper_size: 'Paper', duplex: 'Sides' };
  const VALUE_LABEL = { color: 'Color', monochrome: 'B&W', simplex: 'Single-sided', long: 'Double-sided', short: 'Double-sided (short edge)', all: 'All pages' };
  const isDouble = (job) => job.duplex === 'long' || job.duplex === 'short';

  let selectedFile = null;
  let colorMode = 'color';
  let paperSize = 'A4';
  let sidesMode = 'simplex';
  let flipEdge = 'long';
  let rangeMode = 'all';
  let activeCode = null;
  let activeTimer = null;
  let recentTimer = null;
  let toastTimer = null;

  // ---------- storage (localStorage can throw in private mode) ----------
  function loadRecent() {
    try { const v = JSON.parse(localStorage.getItem(STORAGE_KEY) || '[]'); return Array.isArray(v) ? v : []; }
    catch { return []; }
  }
  function saveRecent(list) {
    try { localStorage.setItem(STORAGE_KEY, JSON.stringify(list.slice(0, MAX_RECENT))); } catch { /* ignore */ }
  }
  function upsertRecent(job) {
    const list = loadRecent().filter((item) => item.tracking_code !== job.tracking_code);
    const previous = loadRecent().find((item) => item.tracking_code === job.tracking_code) || {};
    list.unshift({ ...previous, ...pick(job), saved_at: previous.saved_at || Date.now() });
    list.sort((a, b) => (b.saved_at || 0) - (a.saved_at || 0));
    saveRecent(list);
  }
  function pick(job) {
    const keys = ['tracking_code', 'customer_name', 'original_filename', 'page_count', 'copies', 'color_mode',
      'paper_size', 'page_range', 'duplex', 'sheets', 'status', 'rejection_reason', 'created_at'];
    return Object.fromEntries(keys.filter((k) => job[k] !== undefined).map((k) => [k, job[k]]));
  }

  // ---------- helpers ----------
  async function api(path, options = {}) {
    const response = await fetch(path, options);
    let payload = {};
    try { payload = await response.json(); } catch { /* empty */ }
    if (!response.ok) {
      const detail = Array.isArray(payload.detail) ? payload.detail.map((d) => d.msg).join('; ') : payload.detail;
      const error = new Error(detail || `Request failed (${response.status})`);
      error.status = response.status;
      throw error;
    }
    return payload;
  }
  function showToast(message, isError = false) {
    const toast = $('#toast');
    toast.textContent = message;
    toast.classList.toggle('error', isError);
    toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { toast.hidden = true; }, 3600);
  }
  function normalizeCode(value) {
    const raw = String(value || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
    return raw.length === 8 ? `${raw.slice(0, 4)}-${raw.slice(4)}` : null;
  }
  function specLine(job) {
    const color = job.color_mode === 'monochrome' ? 'B&W' : 'Color';
    const pages = job.page_range && job.page_range !== 'all' ? ` • pages ${job.page_range}` : '';
    const sides = isDouble(job) ? ' • Double-sided' : '';
    const sheets = job.sheets ? ` • ${job.sheets} sheet${job.sheets === 1 ? '' : 's'}` : '';
    return `${job.page_count ?? '?'} pg × ${job.copies ?? 1} • ${color} • ${job.paper_size || 'A4'}${sides}${pages}${sheets}`;
  }
  function timeAgo(iso) {
    const then = Date.parse(iso || '');
    if (!Number.isFinite(then)) return '';
    const s = Math.max(0, Math.round((Date.now() - then) / 1000));
    if (s < 60) return 'just now';
    if (s < 3600) return `${Math.floor(s / 60)}m ago`;
    if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
    return `${Math.floor(s / 86400)}d ago`;
  }
  function trackUrl(code) { return `${location.origin}/?track=${encodeURIComponent(code)}`; }
  async function copyText(text) {
    try { await navigator.clipboard.writeText(text); return true; }
    catch {
      const area = document.createElement('textarea');
      area.value = text; document.body.append(area); area.select();
      const ok = document.execCommand('copy'); area.remove(); return ok;
    }
  }

  // ---------- tracker ----------
  function renderTracker(job) {
    const tracker = $('#tracker');
    tracker.hidden = false;
    $('#tracker-code').textContent = job.tracking_code;
    $('#tracker-file').textContent = `${job.original_filename || 'Document'} · ${specLine(job)}`;
    const status = job.status;
    const double = isDouble(job);
    const eyebrow = { pending_approval: 'REQUEST SENT', queued: 'APPROVED', printing: 'PRINTING NOW', done: 'ALL DONE', rejected: 'NOT PRINTED', failed: 'NEEDS ATTENTION' };
    const title = {
      pending_approval: `Thanks, ${job.customer_name || 'there'}! We've got it.`,
      queued: 'Approved — you\'re in the queue.',
      printing: double ? 'Printing side 1 of 2.' : 'Your file is printing.',
      awaiting_flip: 'Side 1 done — the shop is turning your pages over.',
      backs_queued: 'Printing side 2 of 2.', printing_back: 'Printing side 2 of 2.',
      done: 'Your prints are ready!', rejected: 'This request was not approved.',
      failed: 'The printer hit a snag.',
    };
    if (SIDE_TWO.has(status)) eyebrow[status] = 'PRINTING NOW';
    const printingStep = document.querySelector('#tracker-steps li[data-step="printing"]');
    printingStep.querySelector('strong').textContent = !double ? 'Printing'
      : SIDE_TWO.has(status) ? 'Printing side 2 of 2' : status === 'printing' ? 'Printing side 1 of 2' : 'Printing both sides';
    printingStep.querySelector('small').textContent = double ? 'Double-sided pages are turned over by hand.' : 'Hot off the press.';
    $('#tracker-eyebrow').textContent = eyebrow[status] || 'STATUS';
    $('#tracker-title').textContent = title[status] || STATUS_LABEL[status] || status;
    tracker.dataset.status = status;

    const reached = STEP_ORDER.indexOf(SIDE_TWO.has(status) ? 'printing' : status);
    document.querySelectorAll('#tracker-steps li').forEach((li) => {
      const index = STEP_ORDER.indexOf(li.dataset.step);
      li.classList.toggle('complete', reached > index || status === 'done');
      li.classList.toggle('current', reached === index && status !== 'done');
    });
    $('#tracker-steps').hidden = status === 'rejected';

    const problem = $('#tracker-problem');
    if (status === 'rejected') {
      problem.hidden = false;
      problem.className = 'problem-box rejected';
      problem.textContent = job.rejection_reason ? `Reason: ${job.rejection_reason}` : 'The shop did not give a reason. You can send a new request.';
    } else if (status === 'failed') {
      problem.hidden = false;
      problem.className = 'problem-box failed';
      problem.textContent = 'The shop has been notified and can reprint it. No need to resend.';
    } else if (status === 'done' && job.print_note) {
      problem.hidden = false;
      problem.className = 'problem-box note';
      problem.textContent = job.print_note.replace(' - ', ' — ');
    } else problem.hidden = true;

    const changes = Array.isArray(job.adjustments) ? job.adjustments : [];
    const adjusted = $('#tracker-adjusted');
    adjusted.hidden = changes.length === 0 && !job.owner_message;
    $('#tracker-adjusted-list').replaceChildren(...changes.map((c) => {
      const li = document.createElement('li');
      const show = (v) => VALUE_LABEL[v] ?? String(v);
      li.textContent = `${FIELD_LABEL[c.field] || c.field}: ${show(c.requested)} → ${show(c.current)}`;
      return li;
    }));
    const message = $('#tracker-owner-message');
    message.hidden = !job.owner_message;
    message.textContent = job.owner_message ? `“${job.owner_message}”` : '';
    $('#tracker-adjusted').querySelector('strong').textContent = changes.length ? 'The shop adjusted your request' : 'Message from the shop';

    $('#cancel-request').hidden = status !== 'pending_approval';
    $('#tracker-updated').textContent = `Checked ${new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', second: '2-digit' })}`;
  }

  async function track(code, { scroll = false } = {}) {
    activeCode = code;
    clearTimeout(activeTimer);
    try {
      const job = await api(`/api/requests/${encodeURIComponent(code)}`);
      if (activeCode !== code) return;
      upsertRecent(job);
      renderTracker(job);
      renderRecent();
      if (scroll) $('#tracker').scrollIntoView({ behavior: 'smooth', block: 'start' });
      if (!TERMINAL.has(job.status)) scheduleActive(job.status === 'pending_approval' ? 5000 : 3000);
    } catch (error) {
      if (error.status === 404) {
        showToast('No request found for that code.', true);
        if (activeCode === code) closeTracker();
      } else {
        $('#tracker-updated').textContent = 'Offline — retrying…';
        scheduleActive(10000);
      }
      throw error;
    }
  }
  function scheduleActive(delay) {
    clearTimeout(activeTimer);
    if (!document.hidden && activeCode) activeTimer = setTimeout(() => track(activeCode).catch(() => {}), delay);
  }
  function closeTracker() {
    activeCode = null;
    clearTimeout(activeTimer);
    $('#tracker').hidden = true;
    const url = new URL(location.href);
    if (url.searchParams.has('track')) { url.searchParams.delete('track'); history.replaceState(null, '', url); }
  }

  $('#tracker-close').addEventListener('click', closeTracker);
  $('#copy-code').addEventListener('click', async () => {
    if (activeCode && await copyText(activeCode)) showToast('Tracking code copied.');
  });
  $('#share-code').addEventListener('click', async () => {
    if (!activeCode) return;
    const url = trackUrl(activeCode);
    if (navigator.share) {
      try { await navigator.share({ title: 'PrintNow request', text: `Tracking code ${activeCode}`, url }); return; }
      catch (error) { if (error.name === 'AbortError') return; }
    }
    if (await copyText(url)) showToast('Tracking link copied.');
  });
  $('#cancel-request').addEventListener('click', async () => {
    if (!activeCode || !window.confirm('Cancel this print request?')) return;
    try {
      const job = await api(`/api/requests/${encodeURIComponent(activeCode)}`, { method: 'DELETE' });
      upsertRecent(job); renderTracker(job); renderRecent();
      showToast('Request cancelled.');
    } catch (error) { showToast(error.message, true); }
  });

  // ---------- track-a-code form ----------
  $('#track-toggle').addEventListener('click', () => {
    const form = $('#track-form');
    form.hidden = !form.hidden;
    if (!form.hidden) $('#track-input').focus();
  });
  $('#track-input').addEventListener('input', (event) => {
    const raw = event.target.value.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);
    event.target.value = raw.length > 4 ? `${raw.slice(0, 4)}-${raw.slice(4)}` : raw;
  });
  $('#track-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const code = normalizeCode($('#track-input').value);
    const error = $('#track-error');
    if (!code) { error.textContent = 'Codes look like ABCD-2345.'; error.hidden = false; return; }
    error.hidden = true;
    try {
      await track(code, { scroll: true });
      $('#track-form').hidden = true;
      $('#track-input').value = '';
    } catch (e) {
      if (e.status !== 404) { error.textContent = e.message; error.hidden = false; }
    }
  });

  // ---------- recent list ----------
  function renderRecent() {
    const list = loadRecent();
    $('#recent-card').hidden = list.length === 0;
    $('#recent-list').replaceChildren(...list.map((job) => {
      const card = document.createElement('button');
      card.type = 'button';
      card.className = `job-item recent-item${job.tracking_code === activeCode ? ' active' : ''}`;
      const top = document.createElement('div'); top.className = 'job-top';
      const name = document.createElement('h3'); name.className = 'job-name'; name.textContent = job.original_filename || 'Document';
      const badge = document.createElement('span');
      badge.className = `status-badge status-${job.status === 'pending_approval' ? 'pending' : job.status}`;
      badge.textContent = STATUS_LABEL[job.status] || job.status;
      top.append(name, badge);
      const meta = document.createElement('p'); meta.className = 'job-meta';
      meta.textContent = `${job.tracking_code} · ${specLine(job)} · ${timeAgo(job.created_at)}`;
      card.append(top, meta);
      card.addEventListener('click', () => track(job.tracking_code, { scroll: true }).catch(() => {}));
      return card;
    }));
  }
  async function refreshRecent() {
    const open = loadRecent().filter((job) => !TERMINAL.has(job.status) && job.tracking_code !== activeCode);
    await Promise.all(open.map(async (job) => {
      try { upsertRecent(await api(`/api/requests/${encodeURIComponent(job.tracking_code)}`)); }
      catch (error) {
        if (error.status === 404) saveRecent(loadRecent().filter((item) => item.tracking_code !== job.tracking_code));
      }
    }));
    renderRecent();
  }
  function scheduleRecent() {
    clearInterval(recentTimer);
    recentTimer = setInterval(() => { if (!document.hidden) refreshRecent(); }, 15000);
  }

  // ---------- request form ----------
  function setSelectedFile(file) {
    selectedFile = file || null;
    if (!file) {
      $('#file-prompt').textContent = 'Choose a file or drop it here';
      $('#file-details').hidden = true;
      return;
    }
    $('#file-prompt').textContent = file.name;
    const size = file.size < 1024 * 1024 ? `${Math.max(1, Math.round(file.size / 1024))} KB` : `${(file.size / 1024 / 1024).toFixed(1)} MB`;
    $('#file-details').textContent = `${size} · ready to send`;
    $('#file-details').hidden = false;
  }
  $('#file-input').addEventListener('change', () => setSelectedFile($('#file-input').files[0]));
  const dropzone = $('#dropzone');
  for (const name of ['dragenter', 'dragover']) dropzone.addEventListener(name, (e) => { e.preventDefault(); dropzone.classList.add('dragover'); });
  for (const name of ['dragleave', 'drop']) dropzone.addEventListener(name, (e) => { e.preventDefault(); dropzone.classList.remove('dragover'); });
  dropzone.addEventListener('drop', (e) => { const f = e.dataTransfer.files[0]; if (f) setSelectedFile(f); });

  function updateCopies(value) {
    const parsed = Number.parseInt(value, 10);
    $('#copies-input').value = String(Math.max(1, Math.min(50, Number.isFinite(parsed) ? parsed : 1)));
  }
  $('#copies-minus').addEventListener('click', () => updateCopies(Number($('#copies-input').value) - 1));
  $('#copies-plus').addEventListener('click', () => updateCopies(Number($('#copies-input').value) + 1));
  $('#copies-input').addEventListener('change', () => updateCopies($('#copies-input').value));

  document.querySelectorAll('.segmented button').forEach((button) => button.addEventListener('click', () => {
    const group = button.dataset.group;
    document.querySelectorAll(`.segmented button[data-group="${group}"]`).forEach((item) => item.setAttribute('aria-pressed', String(item === button)));
    if (group === 'color') colorMode = button.dataset.value;
    if (group === 'paper') paperSize = button.dataset.value;
    if (group === 'sides') {
      sidesMode = button.dataset.value;
      $('#flip-options').hidden = sidesMode !== 'double';
    }
    if (group === 'flip') flipEdge = button.dataset.value;
    if (group === 'range') {
      rangeMode = button.dataset.value;
      $('#page-range').hidden = rangeMode !== 'custom';
      if (rangeMode === 'custom') $('#page-range').focus();
    }
  }));

  function formError(message) { const el = $('#form-error'); el.textContent = message; el.hidden = !message; }

  $('#request-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    formError('');
    const name = $('#customer-name').value.trim();
    const note = $('#customer-note').value.trim();
    const copies = Number($('#copies-input').value);
    let range = 'all';
    if (rangeMode === 'custom') {
      range = $('#page-range').value.replace(/\s+/g, '');
      if (!/^\d+(-\d+)?(,\d+(-\d+)?)*$/.test(range)) { formError('Page range should look like 1-3,5'); return; }
    }
    if (!name) { formError('Please enter your name or a reference.'); $('#customer-name').focus(); return; }
    if (!selectedFile) { formError('Choose a PDF or image to print.'); return; }
    if (!/\.(pdf|jpe?g|png)$/i.test(selectedFile.name)) { formError('Only PDF, JPG and PNG files are accepted.'); return; }
    if (selectedFile.size > MAX_BYTES) { formError('That file is over the 50 MB limit.'); return; }
    if (!Number.isInteger(copies) || copies < 1 || copies > 50) { formError('Copies must be from 1 to 50.'); return; }

    const form = new FormData();
    form.append('file', selectedFile);
    form.append('customer_name', name);
    form.append('customer_note', note);
    form.append('copies', String(copies));
    form.append('page_range', range);
    form.append('color_mode', colorMode);
    form.append('paper_size', paperSize);
    form.append('duplex', sidesMode === 'double' ? flipEdge : 'simplex');

    const button = $('#send-button');
    button.disabled = true;
    button.querySelector('.button-spinner').hidden = false;
    button.querySelector('.send-label').textContent = 'Uploading…';
    try {
      const job = await api('/api/requests', { method: 'POST', body: form });
      try { localStorage.setItem(NAME_KEY, name); } catch { /* ignore */ }
      upsertRecent(job);
      renderTracker(job);
      activeCode = job.tracking_code;
      scheduleActive(5000);
      renderRecent();
      $('#tracker').scrollIntoView({ behavior: 'smooth', block: 'start' });
      $('#file-input').value = '';
      $('#customer-note').value = '';
      setSelectedFile(null);
    } catch (error) {
      if (error.status === 429) formError('You\'ve sent a lot of requests. Please wait a few minutes and try again.');
      else if (error.status === 413) formError('That file is over the 50 MB limit.');
      else formError(error.message || 'Upload failed. Please try again.');
    } finally {
      button.disabled = false;
      button.querySelector('.button-spinner').hidden = true;
      button.querySelector('.send-label').textContent = 'Send print request';
    }
  });

  // ---------- lifecycle ----------
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { clearTimeout(activeTimer); return; }
    if (activeCode) track(activeCode).catch(() => {});
    refreshRecent();
  });

  try { $('#customer-name').value = localStorage.getItem(NAME_KEY) || ''; } catch { /* ignore */ }
  // Hide the double-sided option when the shop has switched it off.
  api('/api/settings/public').then((settings) => {
    if (settings.duplex_enabled) return;
    $('#sides-field').hidden = true;
    sidesMode = 'simplex';
  }).catch(() => {});
  renderRecent();
  refreshRecent();
  scheduleRecent();
  const deepLink = normalizeCode(new URLSearchParams(location.search).get('track'));
  if (deepLink) track(deepLink, { scroll: true }).catch(() => {});
})();
