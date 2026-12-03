(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const lockView = $('#lock-view');
  const dashboard = $('#dashboard');
  const pinInput = $('#pin-input');
  const pinError = $('#pin-error');
  const pinForm = $('#pin-form');
  const fileInput = $('#file-input');
  const printerSelect = $('#printer-select');
  const filePrompt = $('#file-prompt');
  const fileDetails = $('#file-details');
  const jobList = $('#job-list');
  const toast = $('#toast');
  let pin = null;
  let selectedFile = null;
  let colorMode = 'color';
  let paperSize = 'A4';
  let pollTimer = null;
  let toastTimer = null;
  let isLoadingJobs = false;

  async function api(path, options = {}) {
    const headers = new Headers(options.headers || {});
    if (pin) headers.set('X-Print-Pin', pin);
    const response = await fetch(path, { ...options, headers });
    let payload = {};
    try { payload = await response.json(); } catch { /* empty response */ }
    if (!response.ok) {
      const error = new Error(payload.detail || `Request failed (${response.status})`);
      error.status = response.status;
      throw error;
    }
    return payload;
  }

  function showToast(message, isError = false) {
    toast.textContent = message;
    toast.classList.toggle('error', isError);
    toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { toast.hidden = true; }, 3600);
  }

  function showDashboard() {
    lockView.hidden = true;
    dashboard.hidden = false;
    pinError.hidden = true;
    loadPrinters();
    refreshJobs();
    schedulePoll(0);
  }

  function showLock(message = '') {
    pin = null;
    localStorage.removeItem('print_pin');
    dashboard.hidden = true;
    lockView.hidden = false;
    stopPolling();
    pinInput.value = '';
    pinError.textContent = message;
    pinError.hidden = !message;
    setTimeout(() => pinInput.focus(), 0);
  }

  async function verifyPin(value) {
    const response = await fetch('/api/auth/verify', {
      method: 'POST', headers: { 'X-Print-Pin': value }
    });
    if (response.status === 401) return false;
    if (response.status === 429) throw new Error('Too many PIN attempts. Wait for the five-minute lockout to reset.');
    if (!response.ok) throw new Error('Could not reach the print service. Try again.');
    return true;
  }

  pinForm.addEventListener('submit', async (event) => {
    event.preventDefault();
    const value = pinInput.value.trim();
    if (!value) { pinError.textContent = 'Enter your Print PIN.'; pinError.hidden = false; return; }
    const button = $('#unlock-button');
    button.disabled = true;
    pinError.hidden = true;
    try {
      if (!await verifyPin(value)) {
        pinError.textContent = 'That PIN did not match. Please try again.';
        pinError.hidden = false;
        pinInput.select();
        return;
      }
      pin = value;
      localStorage.setItem('print_pin', value);
      showDashboard();
    } catch (error) {
      pinError.textContent = error.message;
      pinError.hidden = false;
    } finally { button.disabled = false; }
  });

  document.querySelectorAll('.keypad [data-key]').forEach((button) => {
    button.addEventListener('click', () => {
      const key = button.dataset.key;
      if (key === 'back') pinInput.value = pinInput.value.slice(0, -1);
      else pinInput.value += key;
      pinInput.focus();
    });
  });

  $('#lock-button').addEventListener('click', () => showLock());

  async function loadPrinters() {
    try {
      const response = await api('/api/printers');
      const previous = localStorage.getItem('printer_name') || 'default';
      const options = [new Option('System default printer', 'default')];
      for (const name of response.printers || []) options.push(new Option(name, name));
      printerSelect.replaceChildren(...options);
      printerSelect.value = [...printerSelect.options].some((option) => option.value === previous) ? previous : 'default';
      localStorage.setItem('printer_name', printerSelect.value);
    } catch (error) {
      if (error.status === 401) showLock('Your PIN expired. Please unlock again.');
      else showToast(`Could not load printers: ${error.message}`, true);
    }
  }

  printerSelect.addEventListener('change', () => localStorage.setItem('printer_name', printerSelect.value));

  async function checkHealth() {
    const label = $('#server-label');
    const dot = $('.server-dot');
    try {
      const health = await api('/api/health');
      label.textContent = health.status === 'ok' ? 'Printer service online' : 'Printer service unavailable';
      dot.classList.toggle('offline', health.status !== 'ok');
      $('#dry-run-badge').hidden = !health.dry_run;
    } catch {
      label.textContent = 'Printer service unavailable';
      dot.classList.add('offline');
      $('#dry-run-badge').hidden = true;
    }
  }

  function setSelectedFile(file) {
    selectedFile = file || null;
    if (!file) {
      filePrompt.textContent = 'Choose a file or drop it here';
      fileDetails.hidden = true;
      fileDetails.textContent = '';
      return;
    }
    filePrompt.textContent = file.name;
    const size = file.size < 1024 * 1024 ? `${(file.size / 1024).toFixed(0)} KB` : `${(file.size / 1024 / 1024).toFixed(1)} MB`;
    fileDetails.textContent = `${size} · ready to upload`;
    fileDetails.hidden = false;
  }

  fileInput.addEventListener('change', () => setSelectedFile(fileInput.files[0]));
  const dropzone = $('#dropzone');
  for (const eventName of ['dragenter', 'dragover']) dropzone.addEventListener(eventName, (event) => { event.preventDefault(); dropzone.classList.add('dragover'); });
  for (const eventName of ['dragleave', 'drop']) dropzone.addEventListener(eventName, (event) => { event.preventDefault(); dropzone.classList.remove('dragover'); });
  dropzone.addEventListener('drop', (event) => {
    const file = event.dataTransfer.files[0];
    if (file) { setSelectedFile(file); try { fileInput.files = event.dataTransfer.files; } catch { /* mobile browser may make this read-only */ } }
  });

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
  }));

  $('#upload-form').addEventListener('submit', async (event) => {
    event.preventDefault();
    if (!selectedFile) { showToast('Choose a PDF or image first.', true); return; }
    const copies = Number($('#copies-input').value);
    if (!Number.isInteger(copies) || copies < 1 || copies > 50) { showToast('Copies must be from 1 to 50.', true); return; }
    const form = new FormData();
    form.append('file', selectedFile);
    form.append('copies', String(copies));
    form.append('page_range', $('#page-range').value.trim() || 'all');
    form.append('color_mode', colorMode);
    form.append('paper_size', paperSize);
    form.append('printer_name', printerSelect.value || 'default');
    const button = $('#send-button');
    button.disabled = true;
    button.querySelector('.button-spinner').hidden = false;
    button.querySelector('.send-label').textContent = 'Sending…';
    try {
      const job = await api('/api/jobs', { method: 'POST', body: form });
      if (job.id) {
        showToast('Your document was added to the print queue.');
        fileInput.value = '';
        setSelectedFile(null);
        await refreshJobs();
      }
    } catch (error) {
      if (error.status === 401) showLock('Your PIN expired. Please unlock again.');
      else if (error.status === 413) showToast('That file is over the 50 MB upload limit.', true);
      else showToast(error.message || 'Upload failed. Please try again.', true);
    } finally {
      button.disabled = false;
      button.querySelector('.button-spinner').hidden = true;
      button.querySelector('.send-label').textContent = 'Send to Printer';
    }
  });

  function makeJobCard(job) {
    const card = document.createElement('article');
    card.className = 'job-item';
    const top = document.createElement('div');
    top.className = 'job-top';
    const name = document.createElement('h3');
    name.className = 'job-name';
    name.textContent = job.original_filename || 'Untitled document';
    const badge = document.createElement('span');
    badge.className = `status-badge status-${['queued','printing','done','failed'].includes(job.status) ? job.status : 'failed'}`;
    badge.textContent = job.status || 'unknown';
    top.append(name, badge);
    const meta = document.createElement('p');
    meta.className = 'job-meta';
    meta.textContent = `${job.page_count ?? 0} pg × ${job.copies ?? 1} • ${job.color_mode || 'color'} • ${job.paper_size || 'A4'} • printer: ${job.printer_name || 'default'} • pages: ${job.page_range || 'all'}`;
    card.append(top, meta);
    if (job.file_available === false) {
      const purged = document.createElement('p');
      purged.className = 'file-purged';
      purged.textContent = 'File purged';
      card.append(purged);
    }
    if (job.status === 'failed' && job.error_message) {
      const error = document.createElement('div');
      error.className = 'job-error';
      error.textContent = job.error_message;
      card.append(error);
    }
    const actions = document.createElement('div');
    actions.className = 'job-actions';
    const busy = job.status === 'printing';
    if (job.file_available === true) {
      const retry = document.createElement('button');
      retry.type = 'button'; retry.textContent = 'Retry'; retry.disabled = busy;
      retry.addEventListener('click', () => runJobAction(job.id, 'retry'));
      actions.append(retry);
    }
    const remove = document.createElement('button');
    remove.type = 'button'; remove.textContent = 'Delete'; remove.className = 'delete-action'; remove.disabled = busy;
    remove.addEventListener('click', () => runJobAction(job.id, 'delete'));
    actions.append(remove);
    card.append(actions);
    return card;
  }

  async function refreshJobs() {
    if (!pin || isLoadingJobs || document.hidden) return;
    isLoadingJobs = true;
    try {
      const response = await api('/api/jobs');
      $('#global-error').hidden = true;
      const jobs = Array.isArray(response.jobs) ? response.jobs : [];
      jobList.replaceChildren(...jobs.map(makeJobCard));
      $('#queue-empty').hidden = jobs.length > 0;
      $('#last-updated').textContent = `Updated ${new Date().toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`;
      schedulePoll(jobs.some((job) => job.status === 'queued' || job.status === 'printing') ? 3000 : 10000);
    } catch (error) {
      if (error.status === 401) showLock('Your PIN expired. Please unlock again.');
      else $('#global-error').textContent = `Could not refresh the queue: ${error.message}`;
      $('#global-error').hidden = false;
      schedulePoll(10000);
    } finally { isLoadingJobs = false; }
  }

  async function runJobAction(id, action) {
    if (action === 'delete' && !window.confirm('Delete this print job?')) return;
    try {
      await api(`/api/jobs/${encodeURIComponent(id)}${action === 'retry' ? '/retry' : ''}`, { method: action === 'retry' ? 'POST' : 'DELETE' });
      showToast(action === 'retry' ? 'Job added back to the queue.' : 'Job deleted.');
      await refreshJobs();
    } catch (error) {
      if (error.status === 401) showLock('Your PIN expired. Please unlock again.');
      else showToast(error.message, true);
    }
  }

  function stopPolling() { clearTimeout(pollTimer); pollTimer = null; }
  function schedulePoll(delay) {
    stopPolling();
    if (pin && !document.hidden) pollTimer = setTimeout(refreshJobs, delay);
  }
  $('#refresh-button').addEventListener('click', () => { stopPolling(); refreshJobs(); });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stopPolling();
    else if (pin) { checkHealth(); refreshJobs(); }
  });

  checkHealth();
  setInterval(() => { if (!document.hidden) checkHealth(); }, 30000);
  const savedPin = localStorage.getItem('print_pin');
  if (savedPin) {
    verifyPin(savedPin).then((valid) => {
      if (valid) { pin = savedPin; showDashboard(); }
      else showLock();
    }).catch(() => showLock());
  } else showLock();
})();
