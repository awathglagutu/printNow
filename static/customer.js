(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const STORAGE_KEY = 'printnow_requests';
  const NAME_KEY = 'printnow_customer_name';
  const ROOM_KEY = 'printnow_customer_room';
  const MAX_RECENT = 10;
  const MAX_BYTES = 50 * 1024 * 1024;
  const RANGE_RE = /^\d+(-\d+)?(,\d+(-\d+)?)*$/;
  const TERMINAL = new Set(['done', 'failed', 'rejected']);
  const STEP_ORDER = ['pending_approval', 'queued', 'printing', 'final_check', 'done'];
  const STATUS_LABEL = {
    pending_approval: 'Waiting for approval', queued: 'Approved & queued', printing: 'Printing',
    awaiting_flip: 'Printing side 2', backs_queued: 'Printing side 2', printing_back: 'Printing side 2',
    final_check: 'Final check', done: 'Ready · delivering soon', failed: 'Print issue', rejected: 'Rejected',
  };
  const FIELD_LABEL = { copies: 'Copies', page_range: 'Pages', color_mode: 'Color', paper_size: 'Paper', duplex: 'Sides', pages_per_sheet: 'Pages per sheet' };
  const VALUE_LABEL = { color: 'Color', monochrome: 'B&W', simplex: 'Single-sided', long: 'Double-sided', short: 'Double-sided (short edge)', all: 'All pages' };
  const DEFAULT_RATES = { bw_single: 20, bw_double: 30, color_single: 50, color_double: 80, cod: 0, currency: 'RM' };
  // This page needs server API version 5 (room/block field, final check). An older server still
  // running after an update would reject the request with a confusing "Field required".
  const REQUIRED_API = 5;
  const OUTDATED_MESSAGE = 'This print station is running an older version of PrintNow and can\'t take this request. '
    + 'Shop owner: close the old “Remote Print Server” window and run start.bat again.';
  let serverOutdated = false;
  // Above this total (sen), suggest B&W when color is what makes it expensive.
  const PRICEY_TOTAL = 300;
  const isDouble = (job) => job.duplex === 'long' || job.duplex === 'short';

  let maxFiles = 5;
  let rates = { ...DEFAULT_RATES };
  let duplexEnabled = true;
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
  function upsertRecent(batch) {
    const previous = loadRecent().find((item) => item.tracking_code === batch.tracking_code) || {};
    const list = loadRecent().filter((item) => item.tracking_code !== batch.tracking_code);
    const items = Array.isArray(batch.items) ? batch.items : [];
    list.unshift({
      ...previous,
      tracking_code: batch.tracking_code,
      customer_name: batch.customer_name,
      status: batch.status,
      created_at: batch.created_at,
      file_count: batch.file_count ?? items.length,
      first_name: items[0]?.original_filename ?? previous.first_name ?? previous.original_filename,
      total_cents: batch.total_cents,
      saved_at: previous.saved_at || Date.now(),
    });
    list.sort((a, b) => (b.saved_at || 0) - (a.saved_at || 0));
    saveRecent(list);
  }

  // ---------- helpers ----------
  async function api(path, options = {}) {
    const response = await fetch(path, options);
    let payload = {};
    try { payload = await response.json(); } catch { /* empty */ }
    if (!response.ok) {
      // FastAPI validation errors are a list; name the field so the message means something.
      const detail = Array.isArray(payload.detail)
        ? payload.detail.map((d) => `${Array.isArray(d.loc) ? d.loc[d.loc.length - 1] : 'field'}: ${d.msg}`).join('; ')
        : payload.detail;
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
  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
  const money = (cents) => `${rates.currency || 'RM'}${((Number(cents) || 0) / 100).toFixed(2)}`;
  function normalizeCode(value) {
    const raw = String(value || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
    return raw.length === 8 ? `${raw.slice(0, 4)}-${raw.slice(4)}` : null;
  }
  function specLine(job) {
    const color = job.color_mode === 'monochrome' ? 'B&W' : 'Color';
    const pages = job.page_range && job.page_range !== 'all' ? ` • pages ${job.page_range}` : '';
    const sides = (isDouble(job) ? ' • Double-sided' : ' • Single-sided') + (job.pages_per_sheet > 1 ? ` • ${job.pages_per_sheet}/sheet` : '');
    const sheets = job.sheets ? ` • ${plural(job.sheets, 'sheet')}` : '';
    return `${job.page_count ?? '?'} pg × ${job.copies ?? 1} • ${color}${sides} • ${job.paper_size || 'A4'}${pages}${sheets}`;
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
  function statusClass(status) { return `status-badge status-${status === 'pending_approval' ? 'pending' : status}`; }

  /** Price in sen for one file: per sheet; an odd last side of a double-sided
   *  job is charged at the 1-side rate (same rule as pricing.py). */
  function priceFor({ sides, copies, color, double }) {
    const mono = color === 'monochrome';
    const single = mono ? rates.bw_single : rates.color_single;
    const both = mono ? rates.bw_double : rates.color_double;
    const perCopy = double ? Math.floor(sides / 2) * both + (sides % 2) * single : sides * single;
    return perCopy * Math.max(1, copies);
  }

  // ---------- tracker ----------
  function renderTracker(batch) {
    const tracker = $('#tracker');
    tracker.hidden = false;
    const items = Array.isArray(batch.items) ? batch.items : [];
    const status = batch.status;
    $('#tracker-code').textContent = batch.tracking_code;
    $('#tracker-file').textContent = `${plural(items.length, 'file')} · ${plural(batch.total_sheets ?? 0, 'sheet')}`;
    const eyebrow = { pending_approval: 'REQUEST SENT', queued: 'APPROVED', printing: 'PRINTING NOW', final_check: 'FINAL CHECK', done: 'READY · ON ITS WAY SOON', rejected: 'NOT PRINTED', failed: 'NEEDS ATTENTION' };
    const room = (batch.customer_room || '').trim();
    const many = items.length > 1;
    const title = {
      pending_approval: `Thanks, ${batch.customer_name || 'there'}! We've got ${many ? 'them' : 'it'}.`,
      queued: 'Approved — you\'re in the queue.',
      printing: many ? 'Your files are printing.' : 'Your file is printing.',
      final_check: 'Printed! We\'re giving it a final check.',
      done: room ? `Your prints are ready! We'll deliver them to ${room} shortly.` : 'Your prints are ready! We\'ll deliver them to you shortly.',
      rejected: 'This request was not approved.',
      failed: 'The printer hit a snag.',
    };
    $('#tracker-eyebrow').textContent = eyebrow[status] || 'STATUS';
    $('#tracker-title').textContent = title[status] || STATUS_LABEL[status] || status;
    tracker.dataset.status = status;
    $('#done-step-note').textContent = room ? `All done. We'll deliver to ${room} shortly.` : 'All done. We\'ll deliver it to you shortly.';

    const reached = STEP_ORDER.indexOf(status);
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
      problem.textContent = 'See the reason below. You can send a new request.';
    } else if (status === 'failed') {
      problem.hidden = false;
      problem.className = 'problem-box failed';
      problem.textContent = 'The shop has been notified and can reprint it. No need to resend.';
    } else problem.hidden = true;

    $('#tracker-items').replaceChildren(...items.map(renderTrackerItem));
    $('#tracker-total').textContent = money(batch.total_cents);
    $('#tracker-total-label').textContent = status === 'rejected' ? 'Nothing to pay' : 'Total to pay on delivery (COD, free)';
    $('#cancel-request').hidden = !items.some((i) => i.status === 'pending_approval');
    $('#cancel-request').textContent = many ? 'Cancel files still waiting' : 'Cancel request';
    $('#tracker-updated').textContent = `Checked ${new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', second: '2-digit' })}`;
  }

  function renderTrackerItem(item, index) {
    const li = el('li', `tracker-item${item.status === 'rejected' ? ' is-rejected' : ''}`);
    const top = el('div', 'tracker-item-top');
    top.append(el('span', 'tracker-item-name', `${index + 1}. ${item.original_filename || 'Document'}`), el('span', statusClass(item.status), STATUS_LABEL[item.status] || item.status));
    const meta = el('div', 'tracker-item-meta');
    meta.append(el('span', '', specLine(item)), el('strong', 'tracker-item-price', money(item.price_cents)));
    li.append(top, meta);
    const changes = Array.isArray(item.adjustments) ? item.adjustments : [];
    if (changes.length) {
      const show = (field, v) => (field === 'pages_per_sheet' ? `${v} per sheet` : VALUE_LABEL[v] ?? String(v));
      li.append(el('p', 'tracker-item-note adjusted', `Shop changed: ${changes.map((c) => `${FIELD_LABEL[c.field] || c.field} ${show(c.field, c.requested)} → ${show(c.field, c.current)}`).join(' · ')}`));
    }
    if (item.owner_message) li.append(el('p', 'tracker-item-note adjusted', `“${item.owner_message}”`));
    if (item.status === 'rejected') li.append(el('p', 'tracker-item-note rejected', item.rejection_reason ? `Reason: ${item.rejection_reason}` : 'Not approved.'));
    if ((item.status === 'done' || item.status === 'final_check') && item.print_note) li.append(el('p', 'tracker-item-note warn', item.print_note.replace(' - ', ' — ')));
    return li;
  }

  async function track(code, { scroll = false } = {}) {
    activeCode = code;
    clearTimeout(activeTimer);
    try {
      const batch = await api(`/api/requests/${encodeURIComponent(code)}`);
      if (activeCode !== code) return;
      upsertRecent(batch);
      renderTracker(batch);
      renderRecent();
      if (scroll) $('#tracker').scrollIntoView({ behavior: 'smooth', block: 'start' });
      if (!TERMINAL.has(batch.status)) scheduleActive(batch.status === 'pending_approval' || batch.status === 'final_check' ? 5000 : 3000);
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
    if (!activeCode || !window.confirm('Cancel the files that are still waiting for approval?')) return;
    try {
      const batch = await api(`/api/requests/${encodeURIComponent(activeCode)}`, { method: 'DELETE' });
      upsertRecent(batch); renderTracker(batch); renderRecent();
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
    $('#recent-list').replaceChildren(...list.map((entry) => {
      const card = el('button', `job-item recent-item${entry.tracking_code === activeCode ? ' active' : ''}`);
      card.type = 'button';
      const top = el('div', 'job-top');
      const count = entry.file_count || 1;
      const name = (entry.first_name || entry.original_filename || 'Document') + (count > 1 ? ` + ${count - 1} more` : '');
      top.append(el('h3', 'job-name', name), el('span', statusClass(entry.status), STATUS_LABEL[entry.status] || entry.status));
      const price = Number.isFinite(entry.total_cents) ? ` · ${money(entry.total_cents)}` : '';
      card.append(top, el('p', 'job-meta', `${entry.tracking_code} · ${plural(count, 'file')}${price} · ${timeAgo(entry.created_at)}`));
      card.addEventListener('click', () => track(entry.tracking_code, { scroll: true }).catch(() => {}));
      return card;
    }));
  }
  async function refreshRecent() {
    const open = loadRecent().filter((entry) => !TERMINAL.has(entry.status) && entry.tracking_code !== activeCode);
    await Promise.all(open.map(async (entry) => {
      try { upsertRecent(await api(`/api/requests/${encodeURIComponent(entry.tracking_code)}`)); }
      catch (error) {
        if (error.status === 404) saveRecent(loadRecent().filter((item) => item.tracking_code !== entry.tracking_code));
      }
    }));
    renderRecent();
  }
  function scheduleRecent() {
    clearInterval(recentTimer);
    recentTimer = setInterval(() => { if (!document.hidden) refreshRecent(); }, 15000);
  }

  // =====================================================================
  // Request form: up to `maxFiles` files, each with its own settings.
  // Only the active file's settings and preview are shown (tabs + pager).
  // =====================================================================
  let files = [];
  let activeIndex = 0;
  let nextKey = 1;
  let previewTimer = null;
  let previewAll = false;

  // B&W by default so the first price a customer sees isn't a surprise.
  const defaultOptions = () => ({
    copies: 1, color: 'monochrome', sides: 'simplex', flip: 'book', perSheet: 1, paper: 'A4', rangeMode: 'all', rangeText: '',
  });
  const active = () => files[activeIndex] || null;
  const kindOf = (file) => {
    const name = (file.name || '').toLowerCase();
    if (/\.docx?$/.test(name)) return 'word';
    if (/\.(jpe?g|png)$/.test(name) || (file.type || '').startsWith('image/')) return 'image';
    if (/\.pdf$/.test(name) || file.type === 'application/pdf') return 'pdf';
    return null;
  };
  const KIND_LABEL = { pdf: 'PDF', image: 'IMG', word: 'DOC' };

  function rangeInfo(item) {
    if (item.opts.rangeMode !== 'custom') return { range: 'all', problem: null };
    const range = item.opts.rangeText.replace(/\s+/g, '');
    if (!RANGE_RE.test(range)) return { range: 'all', problem: range ? 'Page range should look like 1-3,5' : 'Type the pages to print, e.g. 1-3,5' };
    if (item.doc) {
      const highest = Math.max(...range.split(/[,-]/).map(Number));
      if (highest > item.doc.pageCount) return { range: 'all', problem: `This file has only ${plural(item.doc.pageCount, 'page')}.` };
    }
    return { range, problem: null };
  }
  /** Paper edge for the chosen flip. On a landscape sheet (2 per sheet, slides)
   *  turning pages like a book means flipping on the paper's short edge. */
  function flipEdge(item) {
    const landscape = item.doc
      ? window.PrintPreview.sheetIsLandscape(item.doc, { pageRange: rangeInfo(item).range, pagesPerSheet: item.opts.perSheet })
      : item.opts.perSheet === 2;
    const book = item.opts.flip === 'book';
    return landscape ? (book ? 'short' : 'long') : (book ? 'long' : 'short');
  }
  const duplexOf = (item) => (item.opts.sides === 'double' && duplexEnabled ? flipEdge(item) : 'simplex');

  /** {sheets, cents} for a ready file, or null while loading / on error. */
  function quote(item) {
    if (!item.doc) return null;
    const { range } = rangeInfo(item);
    const duplex = duplexOf(item);
    const counted = window.PrintPreview.count(item.doc.pageCount, {
      pageRange: range, pagesPerSheet: item.opts.perSheet, duplex, copies: item.opts.copies,
    });
    return {
      sheets: counted.sheets,
      cents: priceFor({ sides: counted.sides, copies: item.opts.copies, color: item.opts.color, double: duplex !== 'simplex' }),
    };
  }

  // ---------- adding / replacing / removing files ----------
  function addFiles(list) {
    const incoming = Array.from(list || []);
    const room = maxFiles - files.length;
    if (!incoming.length) return;
    if (room <= 0) { showToast(`You can send up to ${maxFiles} files at once.`, true); return; }
    const accepted = incoming.slice(0, room);
    if (incoming.length > room) showToast(`Only ${maxFiles} files fit in one request; ${incoming.length - room} not added.`, true);
    // New files start with the current file's settings, so a batch is quick to set up.
    const template = active() ? { ...active().opts, rangeMode: 'all', rangeText: '' } : defaultOptions();
    for (const file of accepted) {
      const item = { key: nextKey++, file, opts: { ...template }, doc: null, draftId: null, status: 'loading', error: null };
      files.push(item);
      loadItem(item);
    }
    activeIndex = files.length - accepted.length;
    previewAll = false;
    renderAll();
  }

  function replaceActive(file) {
    const item = active();
    if (!item || !file) return;
    if (item.doc) item.doc.destroy();
    Object.assign(item, { file, doc: null, draftId: null, status: 'loading', error: null });
    item.opts.rangeMode = 'all';
    item.opts.rangeText = '';
    loadItem(item);
    renderAll();
  }

  function removeActive() {
    const item = active();
    if (!item) return;
    if (item.doc) item.doc.destroy();
    item.removed = true;
    files.splice(activeIndex, 1);
    activeIndex = Math.max(0, Math.min(activeIndex, files.length - 1));
    previewAll = false;
    renderAll();
  }

  async function loadItem(item) {
    const { file } = item;
    const kind = kindOf(file);
    const fail = (message) => {
      if (item.file !== file || item.removed) return;
      item.status = 'error';
      item.error = message;
      renderAll();
    };
    if (!kind) return fail('Only PDF, Word, JPG and PNG files can be printed.');
    if (file.size > MAX_BYTES) return fail('This file is over the 50 MB limit.');
    try {
      let source = file;
      if (kind === 'word') {
        // Browsers can't read Word files, so the print station converts it first.
        item.status = 'converting';
        renderAll();
        const form = new FormData();
        form.append('file', file);
        const draft = await api('/api/drafts', { method: 'POST', body: form });
        if (item.file !== file || item.removed) return;
        const response = await fetch(`/api/drafts/${encodeURIComponent(draft.draft_id)}`);
        if (!response.ok) throw new Error('The converted file could not be loaded');
        source = new File([await response.blob()], `${file.name}.pdf`, { type: 'application/pdf' });
        item.draftId = draft.draft_id;
      }
      const doc = await window.PrintPreview.open(source);
      if (item.file !== file || item.removed) { doc.destroy(); return; }
      item.doc = doc;
      item.status = 'ready';
      renderAll();
    } catch (error) {
      fail(error.status === 429 ? 'Too many files converted. Please wait a few minutes.' : error.message);
    }
  }

  // ---------- rendering ----------
  function renderAll() {
    renderTabs();
    renderPanel();
    renderSummary();
  }

  function renderTabs() {
    const tabs = $('#file-tabs');
    tabs.hidden = files.length === 0;
    $('#dropzone').hidden = files.length > 0;
    $('#add-file').hidden = files.length === 0 || files.length >= maxFiles;
    $('#file-count').textContent = `${files.length} of ${maxFiles}`;
    tabs.replaceChildren(...files.map((item, index) => {
      const tab = el('button', `file-tab is-${item.status}`);
      tab.type = 'button';
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', String(index === activeIndex));
      tab.title = item.file.name;
      tab.append(el('span', 'file-tab-number', String(index + 1)), el('span', 'file-tab-name', item.file.name));
      if (item.status === 'error') tab.append(el('span', 'file-tab-flag', '!'));
      else if (item.status !== 'ready') tab.append(el('span', 'file-tab-spinner'));
      tab.addEventListener('click', () => { activeIndex = index; previewAll = false; renderAll(); });
      return tab;
    }));
  }

  function setPressed(group, value) {
    document.querySelectorAll(`.segmented button[data-group="${group}"]`).forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.value === String(value))));
  }

  function renderPanel() {
    const item = active();
    $('#file-panel').hidden = !item;
    if (!item) return;
    const { opts } = item;
    $('#file-kind').textContent = KIND_LABEL[kindOf(item.file)] || 'FILE';
    $('#file-name').textContent = item.file.name;
    const size = item.file.size < 1024 * 1024 ? `${Math.max(1, Math.round(item.file.size / 1024))} KB` : `${(item.file.size / 1024 / 1024).toFixed(1)} MB`;
    $('#file-meta').textContent = item.doc ? `${size} · ${plural(item.doc.pageCount, 'page')}` : size;
    const status = $('#file-status');
    status.hidden = item.status === 'ready';
    status.className = `file-status${item.status === 'error' ? ' is-error' : ''}`;
    status.textContent = item.status === 'error' ? `${item.error} Replace or remove this file.`
      : item.status === 'converting' ? 'Converting the Word file on the print station…' : 'Reading the file…';

    $('#copies-input').value = String(opts.copies);
    setPressed('color', opts.color);
    // When the shop turns double-sided off, the option stays visible but greyed
    // out and fixed to single-sided, with a short note explaining why.
    setPressed('sides', duplexEnabled ? opts.sides : 'simplex');
    setPressed('flip', opts.flip);
    setPressed('nup', opts.perSheet);
    setPressed('paper', opts.paper);
    setPressed('range', opts.rangeMode);
    $('#sides-field').classList.toggle('is-unavailable', !duplexEnabled);
    $('#sides-unavailable').hidden = duplexEnabled;
    document.querySelector('[data-group="sides"][data-value="double"]').disabled = !duplexEnabled;
    $('#flip-options').hidden = !duplexEnabled || opts.sides !== 'double';
    $('#flip-edge-note').textContent = `Prints flipping on the ${flipEdge(item)} edge of the paper.`;
    const rangeInput = $('#page-range');
    rangeInput.hidden = opts.rangeMode !== 'custom';
    if (document.activeElement !== rangeInput) rangeInput.value = opts.rangeText;

    $('#file-position').textContent = `File ${activeIndex + 1} of ${files.length}`;
    $('#prev-file').disabled = activeIndex === 0;
    $('#next-file').disabled = activeIndex >= files.length - 1;
    $('.file-pager').hidden = files.length < 2;
    schedulePreview();
  }

  function schedulePreview() {
    clearTimeout(previewTimer);
    previewTimer = setTimeout(renderPreview, 100);
  }
  async function renderPreview() {
    const item = active();
    const block = $('#preview-block');
    if (!item || !item.doc) {
      block.hidden = !item || item.status === 'error';
      if (!block.hidden) {
        $('#preview-total').textContent = 'Preparing preview…';
        $('#preview-pages').textContent = '';
        $('#preview-warning').hidden = true;
        $('#preview-grid').replaceChildren();
        $('#preview-more').hidden = true;
      }
      return;
    }
    block.hidden = false;
    const { range, problem } = rangeInfo(item);
    const warning = $('#preview-warning');
    warning.textContent = problem ? `${problem} Showing all pages for now.` : '';
    warning.hidden = !problem;
    const opts = {
      pageRange: range, pagesPerSheet: item.opts.perSheet, paperSize: item.opts.paper, colorMode: item.opts.color,
      duplex: duplexOf(item), copies: item.opts.copies, maxSides: previewAll ? 60 : 6,
    };
    const result = await window.PrintPreview.render($('#preview-grid'), item.doc, opts);
    if (active() !== item) return;
    const price = quote(item);
    $('#preview-total').textContent = `${plural(result.sheets, 'sheet')} of paper · ${money(price ? price.cents : 0)}`;
    const copies = opts.copies > 1 ? ` · ${opts.copies} copies` : '';
    $('#preview-pages').textContent = `${result.pages} of ${plural(item.doc.pageCount, 'page')}${copies}`;
    const more = $('#preview-more');
    more.hidden = result.totalSides <= result.shown && !previewAll;
    more.textContent = previewAll ? 'Show fewer' : `Show all ${result.totalSides} sides`;
  }

  function renderSummary() {
    const summary = $('#summary');
    summary.hidden = files.length === 0;
    let total = rates.cod || 0;
    let sheets = 0;
    let pending = false;
    $('#summary-list').replaceChildren(...files.map((item, index) => {
      const price = quote(item);
      const row = el('li', `summary-item${index === activeIndex ? ' is-active' : ''}${item.status === 'error' ? ' is-error' : ''}`);
      const button = el('button', 'summary-link');
      button.type = 'button';
      const label = el('span', 'summary-name');
      label.append(el('span', 'summary-number', `${index + 1}`), el('span', '', item.file.name));
      const detail = el('span', 'summary-detail');
      if (item.status === 'error') detail.textContent = 'Needs fixing';
      else if (!price) { detail.textContent = 'Calculating…'; pending = true; }
      else {
        const sidesText = duplexOf(item) === 'simplex' ? '1-sided' : '2-sided';
        detail.textContent = `${plural(price.sheets, 'sheet')} · ${item.opts.color === 'monochrome' ? 'B&W' : 'Color'} ${sidesText}`;
        total += price.cents;
        sheets += price.sheets;
      }
      const amount = el('strong', 'summary-amount', price ? money(price.cents) : '—');
      button.append(label, detail, amount);
      button.addEventListener('click', () => { activeIndex = index; previewAll = false; renderAll(); });
      row.append(button);
      return row;
    }));
    $('#summary-cod').textContent = rates.cod ? money(rates.cod) : 'Free';
    renderPriceHint(total, pending);
    $('#summary-total').textContent = pending ? `${money(total)}…` : money(total);
    const send = $('#send-button');
    const errors = files.some((i) => i.status === 'error');
    send.disabled = files.length === 0 || pending || errors;
    send.querySelector('.send-label').textContent = files.length === 0 ? 'Add a file to start'
      : errors ? 'Fix or remove the marked file'
        : pending ? 'Preparing files…'
          : `Send ${plural(files.length, 'file')} · ${money(total)}`;
    send.dataset.total = String(total);
    send.dataset.sheets = String(sheets);
  }

  /** Brief nudge when color pushes the total over PRICEY_TOTAL. */
  function renderPriceHint(total, pending) {
    const hint = $('#price-hint');
    const colorFiles = files.filter((item) => item.opts.color === 'color' && quote(item));
    if (pending || total <= PRICEY_TOTAL || !colorFiles.length) { hint.hidden = true; return; }
    let bwTotal = total;
    for (const item of colorFiles) {
      const asBw = quote({ ...item, opts: { ...item.opts, color: 'monochrome' } });
      bwTotal -= quote(item).cents - asBw.cents;
    }
    hint.hidden = false;
    $('#price-hint-text').textContent = `Color makes this pricier — in B&W it's ${money(bwTotal)}.`;
    $('#price-hint-action').textContent = colorFiles.length > 1 ? 'Switch all to B&W' : 'Switch to B&W';
  }
  $('#price-hint-action').addEventListener('click', () => {
    for (const item of files) item.opts.color = 'monochrome';
    renderAll();
    showToast('All files switched to B&W.');
  });

  function renderPriceList() {
    const row = (label, value) => { const r = el('div', 'price-row'); r.append(el('span', '', label), el('strong', '', value)); return r; };
    $('#price-list').replaceChildren(
      row('B&W, 1 side', `${money(rates.bw_single)} / sheet`),
      row('B&W, 2 sides', `${money(rates.bw_double)} / sheet`),
      row('Color, 1 side', `${money(rates.color_single)} / sheet`),
      row('Color, 2 sides', `${money(rates.color_double)} / sheet`),
      row('Cash on delivery (COD)', rates.cod ? money(rates.cod) : 'Free'),
    );
  }
  $('#price-toggle').addEventListener('click', () => {
    const list = $('#price-list');
    list.hidden = !list.hidden;
    $('#price-toggle').setAttribute('aria-expanded', String(!list.hidden));
    $('#price-toggle').textContent = list.hidden ? 'Price list' : 'Hide prices';
  });

  // ---------- control events (all write into the active file) ----------
  function changeActive(mutator) {
    const item = active();
    if (!item) return;
    mutator(item.opts);
    renderPanel();
    renderSummary();
  }
  function updateCopies(value) {
    const parsed = Number.parseInt(value, 10);
    changeActive((o) => { o.copies = Math.max(1, Math.min(50, Number.isFinite(parsed) ? parsed : 1)); });
  }
  $('#copies-minus').addEventListener('click', () => updateCopies(Number($('#copies-input').value) - 1));
  $('#copies-plus').addEventListener('click', () => updateCopies(Number($('#copies-input').value) + 1));
  $('#copies-input').addEventListener('change', () => updateCopies($('#copies-input').value));
  $('#page-range').addEventListener('input', () => changeActive((o) => { o.rangeText = $('#page-range').value; }));

  document.querySelectorAll('.segmented button').forEach((button) => button.addEventListener('click', () => {
    const { group, value } = button.dataset;
    changeActive((o) => {
      if (group === 'color') o.color = value;
      if (group === 'paper') o.paper = value;
      if (group === 'sides') o.sides = value;
      if (group === 'flip') o.flip = value;
      if (group === 'nup') o.perSheet = Number(value);
      if (group === 'range') o.rangeMode = value;
    });
    if (group === 'range' && value === 'custom') $('#page-range').focus();
  }));

  $('#file-input').addEventListener('change', () => { addFiles($('#file-input').files); $('#file-input').value = ''; });
  $('#replace-input').addEventListener('change', () => { replaceActive($('#replace-input').files[0]); $('#replace-input').value = ''; });
  $('#add-file').addEventListener('click', () => $('#file-input').click());
  $('#replace-file').addEventListener('click', () => $('#replace-input').click());
  $('#remove-file').addEventListener('click', removeActive);
  $('#prev-file').addEventListener('click', () => { if (activeIndex > 0) { activeIndex -= 1; previewAll = false; renderAll(); $('#file-tabs').scrollIntoView({ block: 'nearest', behavior: 'smooth' }); } });
  $('#next-file').addEventListener('click', () => { if (activeIndex < files.length - 1) { activeIndex += 1; previewAll = false; renderAll(); $('#file-tabs').scrollIntoView({ block: 'nearest', behavior: 'smooth' }); } });
  $('#preview-more').addEventListener('click', () => { previewAll = !previewAll; renderPreview(); });

  const dropTargets = [$('#dropzone'), $('#file-tabs'), $('.files-head')];
  for (const target of dropTargets) {
    for (const name of ['dragenter', 'dragover']) target.addEventListener(name, (e) => { e.preventDefault(); $('#dropzone').classList.add('dragover'); });
    for (const name of ['dragleave', 'drop']) target.addEventListener(name, (e) => { e.preventDefault(); $('#dropzone').classList.remove('dragover'); });
    target.addEventListener('drop', (e) => addFiles(e.dataTransfer.files));
  }

  // ---------- send ----------
  function formError(message) { const box = $('#form-error'); box.textContent = message; box.hidden = !message; }

  $('#request-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    formError('');
    const name = $('#customer-name').value.trim();
    const note = $('#customer-note').value.trim();
    const room = $('#customer-room').value.trim();
    if (!name) { formError('Please enter your name or a reference.'); $('#customer-name').focus(); return; }
    if (!room) { formError('Please enter your room number and block, e.g. Block A 101.'); $('#customer-room').focus(); return; }
    if (!files.length) { formError('Add at least one file to print.'); return; }
    if (serverOutdated) { formError(OUTDATED_MESSAGE); return; }
    for (const [index, item] of files.entries()) {
      const problem = item.status === 'error' ? item.error : rangeInfo(item).problem;
      if (problem) {
        activeIndex = index;
        renderAll();
        formError(`File ${index + 1} (${item.file.name}): ${problem}`);
        return;
      }
    }

    const form = new FormData();
    form.append('customer_name', name);
    form.append('customer_note', note);
    form.append('customer_room', room);
    const items = [];
    for (const item of files) {
      const entry = {
        copies: item.opts.copies, color_mode: item.opts.color, paper_size: item.opts.paper,
        page_range: rangeInfo(item).range, duplex: duplexOf(item), pages_per_sheet: item.opts.perSheet,
      };
      if (item.draftId) entry.draft_id = item.draftId;
      else { entry.file_index = form.getAll('files').length; form.append('files', item.file); }
      items.push(entry);
    }
    form.append('items', JSON.stringify(items));

    const button = $('#send-button');
    const label = button.querySelector('.send-label').textContent;
    button.disabled = true;
    button.querySelector('.button-spinner').hidden = false;
    button.querySelector('.send-label').textContent = 'Uploading…';
    try {
      const batch = await api('/api/requests', { method: 'POST', body: form });
      try { localStorage.setItem(NAME_KEY, name); localStorage.setItem(ROOM_KEY, room); } catch { /* ignore */ }
      upsertRecent(batch);
      renderTracker(batch);
      activeCode = batch.tracking_code;
      scheduleActive(5000);
      renderRecent();
      $('#tracker').scrollIntoView({ behavior: 'smooth', block: 'start' });
      for (const item of files) if (item.doc) item.doc.destroy();
      files = [];
      activeIndex = 0;
      $('#customer-note').value = '';
      renderAll();
    } catch (error) {
      button.querySelector('.send-label').textContent = label;
      button.disabled = false;
      if (error.status === 429) formError('You\'ve sent a lot of requests. Please wait a few minutes and try again.');
      else if (error.status === 413) formError('One of the files is over the 50 MB limit.');
      else if (error.status === 422) formError(`${OUTDATED_MESSAGE} (${error.message})`);
      else formError(error.message || 'Upload failed. Please try again.');
    } finally {
      button.querySelector('.button-spinner').hidden = true;
    }
  });

  // ---------- lifecycle ----------
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) { clearTimeout(activeTimer); return; }
    if (activeCode) track(activeCode).catch(() => {});
    refreshRecent();
  });

  // ---------- theme (light / dark, switched from the owner's controller) ----------
  const THEME_KEY = 'printnow-theme';
  function applyTheme(theme, animate = true) {
    const next = theme === 'dark' ? 'dark' : 'light';
    const root = document.documentElement;
    if (root.dataset.theme === next) return;
    if (animate) {
      root.classList.add('theme-anim');
      setTimeout(() => root.classList.remove('theme-anim'), 400);
    }
    root.dataset.theme = next;
    const meta = document.querySelector('meta[name=theme-color]');
    if (meta) meta.content = next === 'dark' ? '#0b0f14' : '#f3f6f8';
    try { localStorage.setItem(THEME_KEY, next); } catch { /* ignore */ }
  }
  async function syncTheme() {
    try {
      const response = await fetch('/api/theme', { cache: 'no-store' });
      if (response.ok) applyTheme((await response.json()).theme);
    } catch { /* keep the current look */ }
  }
  syncTheme();
  setInterval(() => { if (!document.hidden) syncTheme(); }, 20000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) syncTheme(); });

  try {
    $('#customer-name').value = localStorage.getItem(NAME_KEY) || '';
    $('#customer-room').value = localStorage.getItem(ROOM_KEY) || '';
  } catch { /* ignore */ }
  renderPriceList();
  renderAll();
  api('/api/settings/public').then((settings) => {
    duplexEnabled = settings.duplex_enabled !== false;
    serverOutdated = !(Number(settings.api_version) >= REQUIRED_API);
    if (Number.isInteger(settings.max_files)) maxFiles = settings.max_files;
    if (settings.pricing) rates = { ...DEFAULT_RATES, ...settings.pricing };
    renderPriceList();
    renderAll();
  }).catch(() => {});
  renderRecent();
  refreshRecent();
  scheduleRecent();
  const deepLink = normalizeCode(new URLSearchParams(location.search).get('track'));
  if (deepLink) track(deepLink, { scroll: true }).catch(() => {});
})();
