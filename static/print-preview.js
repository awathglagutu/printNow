/* Print preview shared by the customer form and the owner dashboard.
 * Renders a PDF or image in the browser (pdf.js) and lays the pages out
 * exactly like layout.py on the server: page range, 1/2/4 pages per sheet,
 * paper size, B&W and double-sided pairs.
 */
(() => {
  'use strict';

  const PAPER = { A4: [595.28, 841.89], Letter: [612, 792] };
  const MARGIN_RATIO = 0.03;
  const THUMB_PX = 420; // longest side of each cached page render (before devicePixelRatio)
  let pdfjsReady = null;

  function loadPdfJs() {
    if (window.pdfjsLib) return Promise.resolve(window.pdfjsLib);
    if (!pdfjsReady) {
      pdfjsReady = new Promise((resolve, reject) => {
        const script = document.createElement('script');
        script.src = '/vendor/pdfjs/pdf.min.js';
        script.onload = () => {
          window.pdfjsLib.GlobalWorkerOptions.workerSrc = '/vendor/pdfjs/pdf.worker.min.js';
          resolve(window.pdfjsLib);
        };
        script.onerror = () => { pdfjsReady = null; reject(new Error('Preview engine failed to load')); };
        document.head.append(script);
      });
    }
    return pdfjsReady;
  }

  /** Open a File/Blob (PDF, JPG or PNG). Returns a document handle. */
  async function open(source) {
    const type = (source.type || '').toLowerCase();
    const name = (source.name || '').toLowerCase();
    const isImage = type.startsWith('image/') || /\.(jpe?g|png)$/.test(name);
    if (isImage) {
      const url = URL.createObjectURL(source);
      const image = new Image();
      await new Promise((resolve, reject) => {
        image.onload = resolve;
        image.onerror = () => reject(new Error('This image could not be read'));
        image.src = url;
      });
      return {
        pageCount: 1,
        sizes: [{ w: image.naturalWidth, h: image.naturalHeight }],
        async bitmap() { return image; },
        destroy() { URL.revokeObjectURL(url); },
      };
    }
    const pdfjs = await loadPdfJs();
    const data = new Uint8Array(await source.arrayBuffer());
    let pdf;
    try {
      pdf = await pdfjs.getDocument({ data, isEvalSupported: false }).promise;
    } catch (error) {
      throw new Error(error && error.name === 'PasswordException'
        ? 'This PDF is password-protected and cannot be printed'
        : 'This PDF could not be read');
    }
    const sizes = [];
    for (let i = 1; i <= pdf.numPages; i += 1) {
      // Sizes of the first pages decide the layout; reading all is cheap for normal documents.
      const page = await pdf.getPage(i);
      const viewport = page.getViewport({ scale: 1 });
      sizes.push({ w: viewport.width, h: viewport.height });
      if (i >= 400) break; // very long files: assume the rest match
    }
    while (sizes.length < pdf.numPages) sizes.push(sizes[sizes.length - 1]);
    const cache = new Map();
    return {
      pageCount: pdf.numPages,
      sizes,
      async bitmap(index) {
        if (cache.has(index)) return cache.get(index);
        const promise = (async () => {
          const page = await pdf.getPage(index + 1);
          const base = page.getViewport({ scale: 1 });
          const ratio = Math.min(window.devicePixelRatio || 1, 2);
          const scale = (THUMB_PX * ratio) / Math.max(base.width, base.height);
          const viewport = page.getViewport({ scale });
          const canvas = document.createElement('canvas');
          canvas.width = Math.ceil(viewport.width);
          canvas.height = Math.ceil(viewport.height);
          await page.render({ canvasContext: canvas.getContext('2d'), viewport }).promise;
          return canvas;
        })();
        cache.set(index, promise);
        return promise;
      },
      destroy() { pdf.destroy(); cache.clear(); },
    };
  }

  function selectedPages(range, count) {
    const value = String(range || 'all').replace(/\s+/g, '').toLowerCase();
    if (!value || value === 'all') return Array.from({ length: count }, (_, i) => i);
    const pages = [];
    const seen = new Set();
    for (const part of value.split(',')) {
      const [a, b] = part.split('-').map(Number);
      if (!Number.isInteger(a)) continue;
      const end = Number.isInteger(b) ? b : a;
      for (let n = a; n <= end; n += 1) {
        if (n >= 1 && n <= count && !seen.has(n - 1)) { seen.add(n - 1); pages.push(n - 1); }
      }
    }
    return pages;
  }

  /** [rows, cols, sheetLandscape] — same rule as layout.grid(). */
  function grid(perSheet, landscapePages) {
    if (perSheet === 2) return landscapePages ? [2, 1, false] : [1, 2, true];
    if (perSheet === 4) return [2, 2, landscapePages];
    return [1, 1, landscapePages];
  }

  /** Whether the printed sheet is landscape for these options (layout.grid rule). */
  function sheetIsLandscape(doc, opts) {
    const perSheet = [1, 2, 4].includes(Number(opts.pagesPerSheet)) ? Number(opts.pagesPerSheet) : 1;
    const indexes = selectedPages(opts.pageRange, doc.pageCount);
    const first = doc.sizes[indexes[0] ?? 0] || { w: 1, h: 1.4 };
    return grid(perSheet, first.w > first.h)[2];
  }

  function isDouble(duplex) { return duplex === 'long' || duplex === 'short'; }

  /** Printed sides and physical sheets (all copies). */
  function count(pageCount, opts) {
    const pages = selectedPages(opts.pageRange, pageCount).length || pageCount;
    const sides = Math.ceil(pages / (opts.pagesPerSheet || 1));
    const perCopy = isDouble(opts.duplex) ? Math.ceil(sides / 2) : sides;
    return { pages, sides, sheets: perCopy * Math.max(1, Number(opts.copies) || 1) };
  }

  /**
   * Render sheets into `container`. opts: { pageRange, pagesPerSheet, paperSize,
   * colorMode, duplex, copies, maxSides }. Returns { pages, sides, sheets, shown }.
   * A newer call cancels an older one still drawing in the same container.
   */
  async function render(container, doc, opts) {
    const token = Symbol('render');
    container._previewToken = token;
    const perSheet = [1, 2, 4].includes(Number(opts.pagesPerSheet)) ? Number(opts.pagesPerSheet) : 1;
    const indexes = selectedPages(opts.pageRange, doc.pageCount);
    const totals = count(doc.pageCount, { ...opts, pagesPerSheet: perSheet });
    const sides = [];
    for (let i = 0; i < indexes.length; i += perSheet) sides.push(indexes.slice(i, i + perSheet));
    const maxSides = opts.maxSides || 8;
    const shown = sides.slice(0, maxSides);
    const first = doc.sizes[indexes[0] ?? 0] || { w: 1, h: 1.4 };
    const [rows, cols, sheetLandscape] = grid(perSheet, first.w > first.h);
    const [paperW, paperH] = PAPER[opts.paperSize] || PAPER.A4;
    const double = isDouble(opts.duplex);

    container.classList.toggle('pv-mono', opts.colorMode === 'monochrome');
    const fragment = document.createDocumentFragment();
    const jobs = [];
    shown.forEach((pageIndexes, sideIndex) => {
      // 1 per sheet: the paper turns to match each page, like SumatraPDF's auto-rotate.
      const pageSize = doc.sizes[pageIndexes[0]] || first;
      const landscape = perSheet === 1 ? pageSize.w > pageSize.h : sheetLandscape;
      const sheetW = landscape ? paperH : paperW;
      const sheetH = landscape ? paperW : paperH;
      const gap = perSheet === 1 ? 0 : MARGIN_RATIO * Math.min(sheetW, sheetH);
      const cellW = (sheetW - 2 * gap - (cols - 1) * gap) / cols;
      const cellH = (sheetH - 2 * gap - (rows - 1) * gap) / rows;

      const figure = document.createElement('figure');
      figure.className = 'pv-item';
      const sheet = document.createElement('div');
      sheet.className = 'pv-sheet';
      sheet.style.aspectRatio = `${sheetW} / ${sheetH}`;
      pageIndexes.forEach((pageIndex, slot) => {
        const size = doc.sizes[pageIndex] || first;
        const scale = Math.min(cellW / size.w, cellH / size.h);
        const row = Math.floor(slot / cols);
        const col = slot % cols;
        const w = size.w * scale;
        const h = size.h * scale;
        const x = gap + col * (cellW + gap) + (cellW - w) / 2;
        const y = gap + row * (cellH + gap) + (cellH - h) / 2;
        const canvas = document.createElement('canvas');
        canvas.className = 'pv-page';
        Object.assign(canvas.style, {
          left: `${(x / sheetW) * 100}%`, top: `${(y / sheetH) * 100}%`,
          width: `${(w / sheetW) * 100}%`, height: `${(h / sheetH) * 100}%`,
        });
        canvas.setAttribute('aria-label', `Page ${pageIndex + 1}`);
        sheet.append(canvas);
        jobs.push({ canvas, pageIndex });
      });
      const caption = document.createElement('figcaption');
      const pageLabel = pageIndexes.length > 1
        ? `pages ${pageIndexes[0] + 1}–${pageIndexes[pageIndexes.length - 1] + 1}` : `page ${pageIndexes[0] + 1}`;
      caption.textContent = double
        ? `Sheet ${Math.floor(sideIndex / 2) + 1} · ${sideIndex % 2 ? 'back' : 'front'} · ${pageLabel}`
        : `Sheet ${sideIndex + 1} · ${pageLabel}`;
      figure.append(sheet, caption);
      fragment.append(figure);
    });
    container.replaceChildren(fragment);

    for (const { canvas, pageIndex } of jobs) {
      if (container._previewToken !== token) break;
      try {
        const source = await doc.bitmap(pageIndex);
        if (container._previewToken !== token) break;
        canvas.width = source.naturalWidth || source.width;
        canvas.height = source.naturalHeight || source.height;
        canvas.getContext('2d').drawImage(source, 0, 0, canvas.width, canvas.height);
      } catch { canvas.classList.add('pv-error'); }
    }
    return { ...totals, shown: shown.length, totalSides: sides.length };
  }

  window.PrintPreview = { open, render, count, selectedPages, sheetIsLandscape };
})();
