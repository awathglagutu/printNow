(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const PIN_KEY = 'print_pin';
  const PRINTER_KEY = 'printer_name';
  const BIG_JOB_SHEETS = 20;
  const HISTORY_FILTERS = {
    all: ['queued', 'printing', 'done', 'failed', 'rejected'],
    active: ['queued', 'printing'],
    done: ['done'],
    issues: ['failed', 'rejected'],
  };
  const STATUS_LABEL = { pending_approval: 'Pending', queued: 'Queued', printing: 'Printing', done: 'Done', failed: 'Failed', rejected: 'Rejected' };

  let pin = null;
  let jobs = [];
  let activeTab = 'pending';
  let historyFilter = 'all';
  let pollTimer = null;
  let toastTimer = null;
  let loading = false;
  let knownPending = null;
  const busy = new Set();

  const store = {
    get(key) { try { return localStorage.getItem(key); } catch { return null; } },
    set(key, value) { try { localStorage.setItem(key, value); } catch { /* ignore */ } },
    remove(key) { try { localStorage.removeItem(key); } catch { /* ignore */ } },
  };

  async function api(path, options = {}) {
    const headers = new Headers(options.headers || {});
    if (pin) headers.set('X-Print-Pin', pin);
    const response = await fetch(path, { ...options, headers });
    if (options.raw && response.ok) return response;
    let payload = {};
    try { payload = await response.json(); } catch { /* empty */ }
    if (!response.ok) {
      const error = new Error(payload.detail || `Request failed (${response.status})`);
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

  // ---------- lock screen ----------
  function showDashboard() {
    $('#lock-view').hidden = true;
    $('#dashboard').hidden = false;
    loadPrinters();
    refreshJobs();
  }
  function showLock(message = '') {
    pin = null;
    store.remove(PIN_KEY);
    $('#dashboard').hidden = true;
    $('#lock-view').hidden = false;
    stopPolling();
    $('#pin-input').value = '';
    $('#pin-error').textContent = message;
    $('#pin-error').hidden = !message;
    document.title = 'PrintNow · Owner';
    setTimeout(() => $('#pin-input').focus(), 0);
  }
  function handleAuthError(error) {
    if (error.status === 401) { showLock('Your PIN expired. Please unlock again.'); return true; }
    return false;
  }
  async function verifyPin(value) {
    const response = await fetch('/api/auth/verify', { method: 'POST', headers: { 'X-Print-Pin': value } });
    if (response.status === 401) return false;
    if (response.status === 429) throw new Error('Too many PIN attempts. Wait for the five-minute lockout to reset.');
    if (!response.ok) throw new Error('Could not reach the print service. Try again.');
    return true;
  }
  $('#pin-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    const value = $('#pin-input').value.trim();
    const error = $('#pin-error');
    if (!value) { error.textContent = 'Enter your Print PIN.'; error.hidden = false; return; }
    $('#unlock-button').disabled = true;
    error.hidden = true;
    try {
      if (!await verifyPin(value)) {
        error.textContent = 'That PIN did not match. Please try again.';
        error.hidden = false;
        $('#pin-input').select();
        return;
      }
      pin = value;
      store.set(PIN_KEY, value);
      showDashboard();
    } catch (e) { error.textContent = e.message; error.hidden = false; }
    finally { $('#unlock-button').disabled = false; }
  });
  document.querySelectorAll('.keypad [data-key]').forEach((button) => button.addEventListener('click', () => {
    const input = $('#pin-input');
    input.value = button.dataset.key === 'back' ? input.value.slice(0, -1) : input.value + button.dataset.key;
    input.focus();
  }));
  $('#lock-button').addEventListener('click', () => showLock());

  // ---------- host / printers ----------
  async function checkHealth() {
    const dot = $('.server-dot');
    try {
      const health = await api('/api/health');
      $('#server-label').textContent = 'Print server online';
      dot.classList.remove('offline');
      $('#dry-run-badge').hidden = !health.dry_run;
    } catch {
      $('#server-label').textContent = 'Print server unreachable';
      dot.classList.add('offline');
      $('#dry-run-badge').hidden = true;
    }
  }
  async function loadPrinters() {
    const select = $('#printer-select');
    try {
      const response = await api('/api/printers');
      const previous = store.get(PRINTER_KEY) || 'default';
      const options = [new Option('System default printer', 'default'), ...(response.printers || []).map((n) => new Option(n, n))];
      select.replaceChildren(...options);
      select.value = [...select.options].some((o) => o.value === previous) ? previous : 'default';
    } catch (error) {
      if (!handleAuthError(error)) select.title = `Could not list printers: ${error.message}`;
    }
  }
  $('#printer-select').addEventListener('change', (e) => store.set(PRINTER_KEY, e.target.value));

  // ---------- helpers ----------
  function timeAgo(iso) {
    const then = Date.parse(iso || '');
    if (!Number.isFinite(then)) return '';
    const s = Math.max(0, Math.round((Date.now() - then) / 1000));
    if (s < 60) return 'just now';
    if (s < 3600) return `${Math.floor(s / 60)}m ago`;
    if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
    return `${Math.floor(s / 86400)}d ago`;
  }
  /** Pages actually printed per copy, honouring page_range when it parses. */
  function pagesPerCopy(job) {
    const total = Number(job.page_count) || 0;
    if (!job.page_range || job.page_range === 'all') return total;
    const pages = new Set();
    for (const part of String(job.page_range).split(',')) {
      const [a, b] = part.split('-').map(Number);
      if (!Number.isFinite(a)) return total;
      for (let p = a; p <= (Number.isFinite(b) ? b : a) && p <= total; p += 1) pages.add(p);
    }
    return pages.size || total;
  }
  function sheets(job) { return pagesPerCopy(job) * (Number(job.copies) || 1); }
  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function chip(text, variant) { return el('span', `chip chip-${variant}`, text); }

  function specChips(job) {
    const row = el('div', 'chip-row');
    const mono = job.color_mode === 'monochrome';
    row.append(chip(mono ? 'B&W' : 'COLOR', mono ? 'mono' : 'color'));
    const perCopy = pagesPerCopy(job);
    row.append(chip(`${perCopy} pg × ${job.copies} = ${sheets(job)} sheets`, 'volume'));
    row.append(chip(job.paper_size || 'A4', 'neutral'));
    const custom = job.page_range && job.page_range !== 'all';
    row.append(chip(`Pages: ${job.page_range || 'all'}`, custom ? 'warn' : 'neutral'));
    return row;
  }

  function cardHeader(job, badge) {
    const top = el('div', 'job-top');
    const left = el('div', 'job-heading');
    left.append(el('h3', 'customer-name', job.customer_name || 'Guest'), el('p', 'job-file', job.original_filename || 'Untitled document'));
    const right = el('div', 'job-side');
    if (badge) right.append(badge);
    right.append(el('span', 'code-pill mono', job.tracking_code || `#${job.id}`), el('span', 'time-ago', timeAgo(job.created_at)));
    top.append(left, right);
    return top;
  }

  function actionButton(label, className, onClick, disabled = false) {
    const button = el('button', className, label);
    button.type = 'button';
    button.disabled = disabled;
    button.addEventListener('click', onClick);
    return button;
  }

  function makePendingCard(job) {
    const card = el('article', 'job-item triage-card');
    card.append(cardHeader(job), specChips(job));
    if (job.customer_note) card.append(el('div', 'note-callout', job.customer_note));
    if (!job.file_available) card.append(el('p', 'job-error', 'Staged file is missing — this request can only be rejected.'));
    const isBusy = busy.has(job.id);
    const actions = el('div', 'job-actions triage-actions');
    actions.append(
      actionButton('Preview PDF', 'action-outline', () => previewJob(job), !job.file_available),
      actionButton('Reject', 'delete-action', () => rejectJob(job), isBusy),
      actionButton(isBusy ? 'Working…' : 'Approve & Print', 'action-primary', () => approveJob(job), isBusy || !job.file_available),
    );
    card.append(actions);
    return card;
  }

  function makeHistoryCard(job) {
    const card = el('article', `job-item history-card status-card-${job.status}`);
    card.append(cardHeader(job, el('span', `status-badge status-${job.status}`, STATUS_LABEL[job.status] || job.status)));
    card.append(el('p', 'job-meta',
      `${job.page_count ?? 0} pg × ${job.copies ?? 1} • ${job.color_mode === 'monochrome' ? 'B&W' : 'color'} • ${job.paper_size || 'A4'} • pages: ${job.page_range || 'all'} • printer: ${job.printer_name || 'default'}`));
    if (job.status === 'printing') card.append(el('div', 'progress-bar'));
    if (job.status === 'failed' && job.error_message) card.append(el('div', 'job-error', job.error_message));
    if (job.status === 'rejected') card.append(el('div', 'job-error rejected-reason', job.rejection_reason ? `Rejected: ${job.rejection_reason}` : 'Rejected (no reason given)'));
    if (job.file_available === false && job.status !== 'queued') card.append(el('p', 'file-purged', 'File purged'));
    const actions = el('div', 'job-actions');
    const printing = job.status === 'printing';
    if (job.file_available && ['done', 'failed'].includes(job.status)) {
      actions.append(actionButton('Retry', '', () => runAction(job, 'retry'), busy.has(job.id)));
    }
    actions.append(actionButton('Delete', 'delete-action', () => runAction(job, 'delete'), printing || busy.has(job.id)));
    card.append(actions);
    return card;
  }

  function render() {
    const pending = jobs.filter((j) => j.status === 'pending_approval').sort((a, b) => a.id - b.id);
    const allowed = HISTORY_FILTERS[historyFilter];
    const history = jobs.filter((j) => allowed.includes(j.status));
    $('#pending-list').replaceChildren(...pending.map(makePendingCard));
    $('#pending-empty').hidden = pending.length > 0;
    $('#history-list').replaceChildren(...history.map(makeHistoryCard));
    $('#history-empty').hidden = history.length > 0;
    $('#pending-count').textContent = String(pending.length);
    $('#pending-count').classList.toggle('has-items', pending.length > 0);
    document.title = pending.length ? `(${pending.length}) PrintNow · Owner` : 'PrintNow · Owner';
  }

  async function refreshJobs() {
    if (!pin || loading || document.hidden) return;
    loading = true;
    try {
      const response = await api('/api/jobs?limit=50');
      jobs = Array.isArray(response.jobs) ? response.jobs : [];
      $('#global-error').hidden = true;
      const pendingCount = response.pending_count ?? jobs.filter((j) => j.status === 'pending_approval').length;
      if (knownPending !== null && pendingCount > knownPending) showToast(`New print request${pendingCount - knownPending > 1 ? 's' : ''} waiting.`);
      knownPending = pendingCount;
      render();
      $('#last-updated').textContent = `Updated ${new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`;
      const active = jobs.some((j) => ['pending_approval', 'queued', 'printing'].includes(j.status));
      schedulePoll(active ? 3000 : 10000);
    } catch (error) {
      if (!handleAuthError(error)) {
        $('#global-error').textContent = `Could not refresh: ${error.message}`;
        $('#global-error').hidden = false;
        schedulePoll(10000);
      }
    } finally { loading = false; }
  }

  // ---------- actions ----------
  async function previewJob(job) {
    // Open the tab synchronously so mobile popup blockers allow it.
    const tab = window.open('', '_blank');
    if (tab) tab.document.write('<p style="font-family:system-ui;padding:24px">Loading preview…</p>');
    try {
      const response = await api(`/api/jobs/${job.id}/preview`, { raw: true });
      const url = URL.createObjectURL(await response.blob());
      if (tab) tab.location.href = url; else window.location.href = url;
      setTimeout(() => URL.revokeObjectURL(url), 60000);
    } catch (error) {
      if (tab) tab.close();
      if (!handleAuthError(error)) showToast(error.status === 410 ? 'The staged file is no longer available.' : error.message, true);
    }
  }

  async function approveJob(job) {
    const total = sheets(job);
    if (total > BIG_JOB_SHEETS && !window.confirm(`This prints ${total} sheets (${job.color_mode === 'monochrome' ? 'B&W' : 'COLOR'}). Approve?`)) return;
    busy.add(job.id); render();
    try {
      const printer = $('#printer-select').value;
      await api(`/api/jobs/${job.id}/approve`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(printer && printer !== 'default' ? { printer_name: printer } : {}),
      });
      showToast(`Approved — printing ${job.customer_name}'s file.`);
    } catch (error) {
      if (!handleAuthError(error)) showToast(error.message, true);
    } finally { busy.delete(job.id); await refreshJobs(); }
  }

  function askRejectReason(job) {
    const dialog = $('#reject-dialog');
    $('#reject-title').textContent = `Reject ${job.customer_name || 'this'}'s request?`;
    $('#reject-reason').value = '';
    return new Promise((resolve) => {
      if (typeof dialog.showModal !== 'function') {
        const reason = window.prompt('Reason for rejecting (optional):', '');
        resolve(reason === null ? null : reason);
        return;
      }
      dialog.addEventListener('close', () => resolve(dialog.returnValue === 'reject' ? $('#reject-reason').value.trim() : null), { once: true });
      dialog.returnValue = '';
      dialog.showModal();
    });
  }
  document.querySelectorAll('.preset-reasons button').forEach((b) => b.addEventListener('click', () => {
    $('#reject-reason').value = b.dataset.reason;
  }));

  async function rejectJob(job) {
    const reason = await askRejectReason(job);
    if (reason === null) return;
    busy.add(job.id); render();
    try {
      await api(`/api/jobs/${job.id}/reject`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ reason }),
      });
      showToast('Request rejected.');
    } catch (error) {
      if (!handleAuthError(error)) showToast(error.message, true);
    } finally { busy.delete(job.id); await refreshJobs(); }
  }

  async function runAction(job, action) {
    if (action === 'delete' && !window.confirm('Delete this job and its file?')) return;
    busy.add(job.id); render();
    try {
      await api(`/api/jobs/${job.id}${action === 'retry' ? '/retry' : ''}`, { method: action === 'retry' ? 'POST' : 'DELETE' });
      showToast(action === 'retry' ? 'Job added back to the queue.' : 'Job deleted.');
    } catch (error) {
      if (!handleAuthError(error)) showToast(error.message, true);
    } finally { busy.delete(job.id); await refreshJobs(); }
  }

  // ---------- tabs / filters ----------
  document.querySelectorAll('.tab').forEach((tab) => tab.addEventListener('click', () => {
    activeTab = tab.dataset.tab;
    document.querySelectorAll('.tab').forEach((t) => t.setAttribute('aria-selected', String(t === tab)));
    $('#pending-panel').hidden = activeTab !== 'pending';
    $('#history-panel').hidden = activeTab !== 'history';
  }));
  document.querySelectorAll('.filter-chips button').forEach((button) => button.addEventListener('click', () => {
    historyFilter = button.dataset.filter;
    document.querySelectorAll('.filter-chips button').forEach((b) => b.setAttribute('aria-pressed', String(b === button)));
    render();
  }));

  // ---------- polling ----------
  function stopPolling() { clearTimeout(pollTimer); pollTimer = null; }
  function schedulePoll(delay) {
    stopPolling();
    if (pin && !document.hidden) pollTimer = setTimeout(refreshJobs, delay);
  }
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stopPolling();
    else if (pin) { checkHealth(); refreshJobs(); }
  });

  checkHealth();
  setInterval(() => { if (!document.hidden) checkHealth(); }, 30000);
  const savedPin = store.get(PIN_KEY);
  if (savedPin) {
    verifyPin(savedPin).then((valid) => { if (valid) { pin = savedPin; showDashboard(); } else showLock(); }).catch(() => showLock());
  } else showLock();
})();
