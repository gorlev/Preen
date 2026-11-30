(function () {
  'use strict';

  // Header border once the page scrolls.
  var header = document.querySelector('.site-header');
  if (header) {
    var onScroll = function () {
      header.classList.toggle('is-scrolled', window.scrollY > 8);
    };
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
  }

  // Fade sections in as they enter the viewport.
  var reveals = document.querySelectorAll('.reveal');
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (!reduce && 'IntersectionObserver' in window) {
    var observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-visible');
          observer.unobserve(entry.target);
        }
      });
    }, { rootMargin: '0px 0px -10% 0px', threshold: 0.08 });
    reveals.forEach(function (el) { observer.observe(el); });
  } else {
    reveals.forEach(function (el) { el.classList.add('is-visible'); });
  }

  // Screenshot tabs.
  var tablist = document.querySelector('.segmented[role="tablist"]');
  if (tablist) {
    var tabs = Array.prototype.slice.call(tablist.querySelectorAll('[role="tab"]'));
    var select = function (tab, focus) {
      tabs.forEach(function (t) {
        var on = t === tab;
        t.setAttribute('aria-selected', on ? 'true' : 'false');
        t.tabIndex = on ? 0 : -1;
        var panel = document.getElementById(t.getAttribute('aria-controls'));
        if (panel) {
          panel.classList.toggle('is-active', on);
          panel.setAttribute('aria-hidden', on ? 'false' : 'true');
        }
      });
      if (focus) tab.focus();
    };
    tabs.forEach(function (tab, i) {
      tab.addEventListener('click', function () { select(tab, false); });
      tab.addEventListener('keydown', function (e) {
        var next = null;
        if (e.key === 'ArrowRight') next = tabs[(i + 1) % tabs.length];
        else if (e.key === 'ArrowLeft') next = tabs[(i - 1 + tabs.length) % tabs.length];
        else if (e.key === 'Home') next = tabs[0];
        else if (e.key === 'End') next = tabs[tabs.length - 1];
        if (next) { e.preventDefault(); select(next, true); }
      });
    });
    select(tabs[0], false);
  }

  // Latest release: the download buttons fetch the disk image itself, and
  // "What's new" shows the release notes in a dialog. Without the GitHub API
  // (offline, rate limit) everything falls back to the releases page.
  var REPO = 'gorlev/Preen';
  var CACHE_KEY = 'preen.latestRelease';
  var CACHE_AGE = 30 * 60 * 1000;

  function latestRelease() {
    try {
      var cached = JSON.parse(sessionStorage.getItem(CACHE_KEY) || 'null');
      if (cached && Date.now() - cached.at < CACHE_AGE) return Promise.resolve(cached.release);
    } catch (e) { /* storage unavailable */ }
    return fetch('https://api.github.com/repos/' + REPO + '/releases/latest', {
      headers: { Accept: 'application/vnd.github+json' }
    }).then(function (response) {
      if (!response.ok) throw new Error('GitHub answered ' + response.status);
      return response.json();
    }).then(function (data) {
      var dmg = (data.assets || []).filter(function (a) { return /\.dmg$/i.test(a.name); })[0];
      var release = {
        version: String(data.tag_name || '').replace(/^v/, ''),
        name: data.name || data.tag_name || 'Preen',
        date: data.published_at,
        notes: data.body || '',
        page: data.html_url,
        dmg: dmg ? dmg.browser_download_url : null,
        size: dmg ? dmg.size : 0
      };
      try { sessionStorage.setItem(CACHE_KEY, JSON.stringify({ at: Date.now(), release: release })); } catch (e) { /* ignore */ }
      return release;
    });
  }

  function formatSize(bytes) {
    return bytes ? (bytes / 1000000).toFixed(1).replace(/\.0$/, '') + ' MB' : '';
  }
  function formatDate(iso) {
    var date = new Date(iso);
    if (isNaN(date)) return '';
    return date.toLocaleDateString('en', { year: 'numeric', month: 'long', day: 'numeric' });
  }

  // A small, safe Markdown subset for release notes: headings, lists with
  // wrapped lines, paragraphs, bold, inline code and http(s) links.
  function escapeHTML(text) {
    return text.replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }
  function inline(text) {
    return escapeHTML(text)
      .replace(/`([^`]+)`/g, '<code>$1</code>')
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>');
  }
  function renderNotes(markdown) {
    var lines = markdown.replace(/\r\n/g, '\n').split('\n');
    var html = [], list = null, para = null;
    function flush() {
      if (list) { html.push('<ul>' + list.map(function (i) { return '<li>' + inline(i) + '</li>'; }).join('') + '</ul>'); list = null; }
      if (para) {
        var fine = /^SHA-256/i.test(para);
        html.push('<p' + (fine ? ' class="wn-fine"' : '') + '>' + inline(para) + '</p>');
        para = null;
      }
    }
    lines.forEach(function (raw) {
      var line = raw.trim();
      var heading = /^#{1,6}\s+(.*)$/.exec(line);
      var item = /^[-*]\s+(.*)$/.exec(line);
      if (!line) { flush(); return; }
      if (heading) { flush(); html.push('<h3>' + inline(heading[1]) + '</h3>'); return; }
      if (item) {
        if (para) flush();
        list = list || [];
        list.push(item[1]);
        return;
      }
      if (list && /^\s+/.test(raw)) { list[list.length - 1] += ' ' + line; return; }
      if (list) flush();
      para = para ? para + ' ' + line : line;
    });
    flush();
    return html.join('');
  }

  var downloads = Array.prototype.slice.call(document.querySelectorAll('[data-download]'));
  var meta = document.querySelector('[data-download-meta]');
  var dialog = document.getElementById('whats-new');
  var toast = document.getElementById('download-toast');
  var release = latestRelease();

  release.then(function (r) {
    if (r.dmg) downloads.forEach(function (a) { a.href = r.dmg; });
    if (meta && r.version) {
      meta.textContent = ['Version ' + r.version, formatSize(r.size), 'macOS 14 or later', 'Apple Silicon']
        .filter(Boolean).join(' · ');
    }
  }).catch(function () { /* keep the releases page links */ });

  var toastTimer = null;
  function hideToast() {
    if (!toast) return;
    toast.hidden = true;
    toast.classList.remove('is-shown');
    clearTimeout(toastTimer);
  }
  downloads.forEach(function (a) {
    a.addEventListener('click', function () {
      if (!toast || !/\.dmg$/i.test(a.href)) return;
      if (dialog && dialog.open) dialog.close();
      toast.hidden = false;
      toast.classList.remove('is-shown');
      void toast.offsetWidth;
      toast.classList.add('is-shown');
      clearTimeout(toastTimer);
      toastTimer = setTimeout(hideToast, 14000);
    });
  });
  if (toast) toast.querySelector('[data-toast-close]').addEventListener('click', hideToast);

  if (dialog && typeof dialog.showModal === 'function') {
    var body = dialog.querySelector('[data-wn-body]');
    var title = dialog.querySelector('[data-wn-title]');
    var date = dialog.querySelector('[data-wn-date]');
    var filled = false;
    function fill() {
      if (filled) return;
      release.then(function (r) {
        filled = true;
        title.textContent = 'Preen ' + (r.version || '');
        date.textContent = formatDate(r.date);
        body.innerHTML = renderNotes(r.notes) || '<p class="wn-status">No notes for this release.</p>';
      }).catch(function () {
        body.innerHTML = '<p class="wn-status">The release notes could not be loaded. ' +
          '<a href="https://github.com/gorlev/Preen/releases/latest" target="_blank" rel="noopener">Read them on GitHub</a>.</p>';
      });
    }
    document.querySelectorAll('[data-whats-new]').forEach(function (button) {
      button.addEventListener('click', function () {
        fill();
        dialog.showModal();
        body.scrollTop = 0;
      });
    });
    dialog.querySelector('[data-wn-close]').addEventListener('click', function () { dialog.close(); });
    // A click on the dimmed backdrop closes the dialog too.
    dialog.addEventListener('click', function (e) { if (e.target === dialog) dialog.close(); });
  } else {
    document.querySelectorAll('[data-whats-new]').forEach(function (button) {
      button.addEventListener('click', function () {
        window.location.href = 'https://github.com/gorlev/Preen/releases/latest';
      });
    });
  }
})();
