(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const PIN_KEY = 'print_pin';
  const PRINTER_KEY = 'printer_name';
  const BIG_JOB_SHEETS = 20;
  const HOLD = ['awaiting_flip', 'backs_queued', 'printing_back'];
  const HISTORY_FILTERS = {
    all: ['queued', 'printing', ...HOLD, 'done', 'failed', 'rejected'],
    active: ['queued', 'printing', ...HOLD],
    done: ['done'],
    issues: ['failed', 'rejected'],
  };
  const STATUS_LABEL = {
    pending_approval: 'Pending', queued: 'Queued', printing: 'Printing', awaiting_flip: 'Flip needed',
    backs_queued: 'Side 2 next', printing_back: 'Printing side 2', done: 'Done', failed: 'Failed', rejected: 'Rejected',
  };
  const FIELD_LABEL = { copies: 'Copies', page_range: 'Pages', color_mode: 'Color', paper_size: 'Paper', duplex: 'Sides' };
  const VALUE_LABEL = { color: 'Color', monochrome: 'B&W', simplex: 'Single', long: 'Double', short: 'Double (short edge)' };
  const isDouble = (job) => job.duplex === 'long' || job.duplex === 'short';

  let pin = null;
  let jobs = [];
  let activeTab = 'pending';
  let historyFilter = 'all';
  let pollTimer = null;
  let toastTimer = null;
  let loading = false;
  let knownPending = null;
  let settings = {};
  let flipPrompted = null;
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
  function sheets(job) {
    if (Number.isFinite(job.sheets)) return job.sheets;
    const perCopy = isDouble(job) ? Math.ceil(pagesPerCopy(job) / 2) : pagesPerCopy(job);
    return perCopy * (Number(job.copies) || 1);
  }
  function describeAdjustments(job) {
    const show = (v) => VALUE_LABEL[v] ?? String(v);
    return (job.adjustments || []).map((c) => `${FIELD_LABEL[c.field] || c.field}: ${show(c.requested)} → ${show(c.current)}`).join(' · ');
  }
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
    row.append(isDouble(job) ? chip(job.duplex === 'short' ? 'DOUBLE-SIDED · short edge' : 'DOUBLE-SIDED', 'duplex') : chip('Single-sided', 'neutral'));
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
    if (job.adjustments?.length) card.append(el('div', 'adjusted-line', `You changed: ${describeAdjustments(job)}`));
    if (job.owner_message) card.append(el('div', 'adjusted-line', `Message to customer: “${job.owner_message}”`));
    if (!job.file_available) card.append(el('p', 'job-error', 'Staged file is missing — this request can only be rejected.'));
    const isBusy = busy.has(job.id);
    const actions = el('div', 'job-actions triage-actions');
    actions.append(
      actionButton('Preview PDF', 'action-outline', () => previewJob(job), !job.file_available),
      actionButton('Edit', 'action-outline', () => editJob(job), isBusy),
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
      `${job.page_count ?? 0} pg × ${job.copies ?? 1} = ${sheets(job)} sheets • ${job.color_mode === 'monochrome' ? 'B&W' : 'color'} • ${isDouble(job) ? 'double-sided' : 'single-sided'} • ${job.paper_size || 'A4'} • pages: ${job.page_range || 'all'} • printer: ${job.printer_name || 'default'}`));
    if (job.status === 'printing' || job.status === 'printing_back') card.append(el('div', 'progress-bar'));
    if (job.adjustments?.length) card.append(el('div', 'adjusted-line', `Changed: ${describeAdjustments(job)}`));
    if (job.print_note) card.append(el('div', 'adjusted-line', job.print_note));
    if (job.status === 'failed' && job.error_message) card.append(el('div', 'job-error', job.error_message));
    if (job.status === 'rejected') card.append(el('div', 'job-error rejected-reason', job.rejection_reason ? `Rejected: ${job.rejection_reason}` : 'Rejected (no reason given)'));
    if (job.file_available === false && job.status !== 'queued') card.append(el('p', 'file-purged', 'File purged'));
    const actions = el('div', 'job-actions');
    const printing = job.status === 'printing' || job.status === 'printing_back';
    if (job.file_available && ['done', 'failed'].includes(job.status)) {
      actions.append(actionButton(isDouble(job) ? 'Reprint all' : 'Retry', '', () => runAction(job, 'retry'), busy.has(job.id)));
      if (isDouble(job)) actions.append(actionButton('Reprint backs', '', () => runAction(job, 'reprint-backs'), busy.has(job.id)));
    }
    actions.append(actionButton('Delete', 'delete-action', () => runAction(job, 'delete'), printing || busy.has(job.id)));
    card.append(actions);
    return card;
  }

  function renderFlipBanner() {
    const banner = $('#flip-banner');
    const job = jobs.find((j) => HOLD.includes(j.status));
    banner.hidden = !job;
    if (!job) return;
    const waiting = jobs.filter((j) => j.status === 'queued').length;
    const flipping = job.status === 'awaiting_flip';
    banner.classList.toggle('flipping', flipping);
    $('#flip-title').textContent = flipping
      ? `Flip needed: ${job.customer_name} · ${sheets(job)} sheet${sheets(job) === 1 ? '' : 's'}`
      : `Printing side 2 for ${job.customer_name}…`;
    const hint = settings.reload_hint || 'Take the printed stack out without changing its order and reload it the way you did during calibration.';
    $('#flip-hint').textContent = flipping ? `${hint}${job.duplex === 'short' ? ' (short-edge flip)' : ''}` : 'Leave the paper tray alone until side 2 finishes.';
    $('#flip-queue').textContent = waiting ? `${waiting} approved job${waiting === 1 ? '' : 's'} waiting until this finishes.` : '';
    $('#flip-ready').hidden = !flipping;
    $('#flip-cancel').hidden = !flipping;
    $('#flip-ready').disabled = busy.has(job.id);
    $('#flip-cancel').disabled = busy.has(job.id);
    $('#flip-ready').onclick = () => runAction(job, 'flip/ready');
    $('#flip-cancel').onclick = () => {
      if (window.confirm('Skip side 2? The job will finish with only side 1 printed.')) runAction(job, 'flip/cancel');
    };
    if (flipping && flipPrompted !== job.id) {
      flipPrompted = job.id;
      showToast(`Side 1 done for ${job.customer_name}. Flip the stack, then tap “Backs ready”.`);
    }
  }

  function render() {
    renderFlipBanner();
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
      if (response.settings) { settings = response.settings; renderSettings(); }
      $('#global-error').hidden = true;
      const pendingCount = response.pending_count ?? jobs.filter((j) => j.status === 'pending_approval').length;
      if (knownPending !== null && pendingCount > knownPending) showToast(`New print request${pendingCount - knownPending > 1 ? 's' : ''} waiting.`);
      knownPending = pendingCount;
      render();
      $('#last-updated').textContent = `Updated ${new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`;
      const active = jobs.some((j) => ['pending_approval', 'queued', 'printing', ...HOLD].includes(j.status));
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
    const messages = {
      retry: 'Job added back to the queue.', delete: 'Job deleted.', 'flip/ready': 'Printing side 2…',
      'flip/cancel': 'Side 2 skipped.', 'reprint-backs': 'Reload the printed stack, then tap “Backs ready”.',
    };
    try {
      await api(`/api/jobs/${job.id}${action === 'delete' ? '' : `/${action}`}`, { method: action === 'delete' ? 'DELETE' : 'POST' });
      showToast(messages[action]);
    } catch (error) {
      if (!handleAuthError(error)) showToast(error.message, true);
    } finally { busy.delete(job.id); await refreshJobs(); }
  }

  // ---------- edit a pending request ----------
  function editJob(job) {
    const dialog = $('#edit-dialog');
    $('#edit-title').textContent = `Edit ${job.customer_name || 'request'}`;
    $('#edit-subtitle').textContent = `${job.original_filename} · ${job.page_count} page${job.page_count === 1 ? '' : 's'}`;
    $('#edit-copies').value = job.copies;
    $('#edit-color').value = job.color_mode === 'monochrome' ? 'monochrome' : 'color';
    $('#edit-sides').value = job.duplex || 'simplex';
    $('#edit-paper').value = job.paper_size || 'A4';
    $('#edit-range').value = job.page_range || 'all';
    $('#edit-message').value = job.owner_message || '';
    const requested = (job.adjustments || []).length ? `Customer asked for: ${(job.adjustments || []).map((c) => `${FIELD_LABEL[c.field]} ${VALUE_LABEL[c.requested] ?? c.requested}`).join(', ')}` : '';
    $('#edit-requested').textContent = requested;
    $('#edit-requested').hidden = !requested;
    dialog.returnValue = '';
    dialog.showModal();
    dialog.onclose = async () => {
      const choice = dialog.returnValue;
      if (choice !== 'save' && choice !== 'approve') return;
      const body = {
        copies: Number($('#edit-copies').value), color_mode: $('#edit-color').value, duplex: $('#edit-sides').value,
        paper_size: $('#edit-paper').value, page_range: $('#edit-range').value.trim() || 'all',
        owner_message: $('#edit-message').value.trim(),
      };
      busy.add(job.id); render();
      try {
        const updated = await api(`/api/jobs/${job.id}`, {
          method: 'PATCH', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
        });
        busy.delete(job.id);
        if (choice === 'approve') await approveJob(updated);
        else showToast('Changes saved. The customer will see them.');
      } catch (error) {
        if (!handleAuthError(error)) showToast(`Not saved: ${error.message}`, true);
      } finally { busy.delete(job.id); await refreshJobs(); }
    };
  }

  // ---------- double-sided setup ----------
  function renderSettings() {
    if (document.activeElement && $('#setup-panel').contains(document.activeElement)) return;
    $('#set-duplex-enabled').checked = !!settings.duplex_enabled;
    $('#set-reverse').checked = !!settings.reverse_backs;
    $('#set-rotate').checked = !!settings.rotate_backs;
    $('#set-hint').value = settings.reload_hint || '';
    $('#calibrated-at').textContent = settings.calibrated_at
      ? `Calibrated ${new Date(settings.calibrated_at).toLocaleString()}` : 'Not calibrated yet — print the test once, then tick what you saw.';
  }
  async function saveSettings(extra = {}) {
    try {
      settings = await api('/api/settings', {
        method: 'PUT', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          duplex_enabled: $('#set-duplex-enabled').checked, reverse_backs: $('#set-reverse').checked,
          rotate_backs: $('#set-rotate').checked, reload_hint: $('#set-hint').value.trim(), ...extra,
        }),
      });
      if (document.activeElement) document.activeElement.blur();
      renderSettings();
      showToast('Double-sided settings saved.');
    } catch (error) { if (!handleAuthError(error)) showToast(error.message, true); }
  }
  $('#save-settings').addEventListener('click', () => saveSettings({ mark_calibrated: true }));
  $('#set-duplex-enabled').addEventListener('change', () => saveSettings());
  $('#start-calibration').addEventListener('click', async () => {
    try {
      const printer = $('#printer-select').value;
      await api('/api/calibration', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(printer && printer !== 'default' ? { printer_name: printer } : {}),
      });
      showToast('Calibration test queued. Follow the flip prompt at the top.');
      refreshJobs();
    } catch (error) { if (!handleAuthError(error)) showToast(error.message, true); }
  });

  // ---------- tabs / filters ----------
  document.querySelectorAll('.tab').forEach((tab) => tab.addEventListener('click', () => {
    activeTab = tab.dataset.tab;
    document.querySelectorAll('.tab').forEach((t) => t.setAttribute('aria-selected', String(t === tab)));
    $('#pending-panel').hidden = activeTab !== 'pending';
    $('#history-panel').hidden = activeTab !== 'history';
    $('#setup-panel').hidden = activeTab !== 'setup';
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
