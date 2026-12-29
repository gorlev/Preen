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

  // The swan in the hero ruffles its wing when pointed at, and loses a feather
  // when clicked or when a download starts.
  var swan = document.querySelector('[data-swan]');
  var ruffle = function () {
    if (!swan || reduce) return;
    swan.querySelectorAll('.swan, .swan-wing').forEach(function (el) {
      el.classList.remove('is-ruffled');
      void el.getBoundingClientRect();
      el.classList.add('is-ruffled');
    });
  };
  var dropFeather = function (from) {
    if (reduce || !from || !from.animate) return;
    var box = from.getBoundingClientRect();
    var holder = document.createElement('div');
    holder.innerHTML = '<svg class="feather" aria-hidden="true" viewBox="380 370 460 430">' +
      '<path d="M424 760C384 565 544 416 772 408Q810 411 798 444C733 634 570 764 424 760Z"/></svg>';
    var feather = holder.firstChild;
    document.body.appendChild(feather);
    var x = box.left + box.width / 2 - 13;
    var y = box.top + box.height / 2 - 13;
    var fall = Math.min(460, window.innerHeight - y + 30);
    var frames = [];
    for (var i = 0; i <= 24; i++) {
      var t = i / 24;
      var sway = Math.sin(t * Math.PI * 3.5);
      frames.push({
        transform: 'translate(' + (x + sway * 46 * Math.min(1, t * 3) + t * 40).toFixed(1) + 'px,' +
          (y + fall * t - Math.abs(sway) * 14).toFixed(1) + 'px) rotate(' + (sway * 38 + 20).toFixed(1) + 'deg)',
        opacity: t < 0.08 ? t / 0.08 : t > 0.75 ? (1 - t) / 0.25 : 1
      });
    }
    feather.animate(frames, { duration: 3200, easing: 'linear' }).onfinish = function () { feather.remove(); };
  };
  if (swan) {
    swan.addEventListener('pointerenter', ruffle);
    swan.addEventListener('click', function () { ruffle(); dropFeather(swan); });
  }

  // The header link of the section being read.
  var navLinks = Array.prototype.slice.call(document.querySelectorAll('.nav-links a[href^="#"]'));
  if (navLinks.length) {
    var markCurrent = function () {
      var current = null;
      navLinks.forEach(function (link) {
        var section = document.getElementById(link.getAttribute('href').slice(1));
        if (!section) return;
        var box = section.getBoundingClientRect();
        if (box.top <= window.innerHeight * 0.4 && box.bottom > window.innerHeight * 0.4) current = link;
      });
      navLinks.forEach(function (link) {
        if (link === current) link.setAttribute('aria-current', 'true');
        else link.removeAttribute('aria-current');
      });
    };
    markCurrent();
    window.addEventListener('scroll', markCurrent, { passive: true });
    window.addEventListener('resize', markCurrent);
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
  // Page text for the script, written by scripts/build_site.py per language.
  var T = { version: 'Version {version}', macos: 'macOS 14 or later', silicon: 'Apple Silicon',
    noNotes: 'No notes for this release.', loadFailed: 'The release notes could not be loaded.',
    readOnGitHub: 'Read them on GitHub', notesInEnglish: '', dismiss: 'Close', lang: 'en', suggest: {} };
  try {
    var data = JSON.parse(document.getElementById('i18n').textContent);
    Object.keys(data).forEach(function (k) { T[k] = data[k]; });
  } catch (e) { /* keep English */ }
  var LANG = document.documentElement.lang || 'en';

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
    if (!bytes) return '';
    return (bytes / 1000000).toLocaleString(LANG, { maximumFractionDigits: 1 }) + ' MB';
  }
  function formatDate(iso) {
    var date = new Date(iso);
    if (isNaN(date)) return '';
    return date.toLocaleDateString(LANG, { year: 'numeric', month: 'long', day: 'numeric' });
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
      meta.textContent = [T.version.replace('{version}', r.version), formatSize(r.size), T.macos, T.silicon]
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
      dropFeather(a);
      if (!toast || !/\.dmg$/i.test(a.href)) return;
      if (dialog && dialog.open) dialog.close();
      var suggestion = document.querySelector('.lang-suggest');
      if (suggestion) suggestion.remove();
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
        var note = T.notesInEnglish ? '<p class="wn-lang-note">' + escapeHTML(T.notesInEnglish) + '</p>' : '';
        body.innerHTML = note + (renderNotes(r.notes) ||
          '<p class="wn-status">' + escapeHTML(T.noNotes) + '</p>');
      }).catch(function () {
        body.innerHTML = '<p class="wn-status">' + escapeHTML(T.loadFailed) + ' ' +
          '<a href="https://github.com/gorlev/Preen/releases/latest" target="_blank" rel="noopener">' +
          escapeHTML(T.readOnGitHub) + '</a></p>';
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

  // Preen for the iPhone: the newest file in the source other tools read too.
  var phoneSource = document.querySelector('[data-phone-source]');
  if (phoneSource && window.fetch) {
    fetch(phoneSource.getAttribute('data-phone-source')).then(function (response) {
      if (response.status === 404) return null;
      if (!response.ok) throw new Error(response.status);
      return response.json();
    }).then(function (source) {
      var app = source && source.apps && source.apps[0];
      var newest = app && app.versions && app.versions[0];
      if (newest && /^https:\/\/github\.com\/gorlev\/Preen\//.test(newest.downloadURL)) {
        phoneSource.querySelector('[data-ipa]').href = newest.downloadURL;
      } else {
        // Nothing to add or download yet.
        phoneSource.hidden = true;
        document.querySelector('[data-phone-soon]').hidden = false;
      }
    }).catch(function () { /* keep the links */ });
  }

  // Sends the page to the Mac with AirDrop or Messages, or copies its address.
  document.querySelectorAll('[data-share]').forEach(function (button) {
    button.addEventListener('click', function () {
      var url = button.getAttribute('data-share');
      if (navigator.share) {
        navigator.share({ title: 'Preen', url: url }).catch(function () { /* closed */ });
        return;
      }
      if (!navigator.clipboard) { window.prompt('', url); return; }
      navigator.clipboard.writeText(url).then(function () {
        var label = button.querySelector('span');
        var text = label.textContent;
        label.textContent = T.copied;
        setTimeout(function () { label.textContent = text; }, 2500);
      }).catch(function () { window.prompt('', url); });
    });
  });

  // Language picker in the header: a small menu of the site's languages.
  var LANG_KEY = 'preen.siteLanguage';
  function remember(code) { try { localStorage.setItem(LANG_KEY, code); } catch (e) { /* ignore */ } }
  document.querySelectorAll('[data-lang]').forEach(function (link) {
    link.addEventListener('click', function () { remember(link.getAttribute('data-lang')); });
  });
  var picker = document.querySelector('[data-lang-picker]');
  if (picker) {
    var button = picker.querySelector('[data-lang-button]');
    var menu = picker.querySelector('[data-lang-menu]');
    var items = Array.prototype.slice.call(menu.querySelectorAll('a'));
    function setOpen(open, focusItem) {
      menu.hidden = !open;
      button.setAttribute('aria-expanded', open ? 'true' : 'false');
      picker.classList.toggle('is-open', open);
      if (open && focusItem) {
        var current = menu.querySelector('[aria-checked="true"]') || items[0];
        current.focus();
      }
    }
    button.addEventListener('click', function () { setOpen(menu.hidden, false); });
    button.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowDown' || e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setOpen(true, true); }
    });
    menu.addEventListener('keydown', function (e) {
      var i = items.indexOf(document.activeElement);
      if (e.key === 'ArrowDown') { e.preventDefault(); items[(i + 1) % items.length].focus(); }
      else if (e.key === 'ArrowUp') { e.preventDefault(); items[(i - 1 + items.length) % items.length].focus(); }
      else if (e.key === 'Home') { e.preventDefault(); items[0].focus(); }
      else if (e.key === 'End') { e.preventDefault(); items[items.length - 1].focus(); }
      else if (e.key === 'Escape' || e.key === 'Tab') { setOpen(false); if (e.key === 'Escape') button.focus(); }
    });
    document.addEventListener('click', function (e) {
      if (!picker.contains(e.target)) setOpen(false);
    });
  }

  // Suggests the visitor's own language once, in that language. Never
  // redirects: a choice made in the picker or a dismissed suggestion sticks.
  (function suggestLanguage() {
    var stored = null;
    try { stored = localStorage.getItem(LANG_KEY); } catch (e) { /* ignore */ }
    if (stored) return;
    var preferred = (navigator.languages || [navigator.language || '']).map(function (l) {
      return String(l).slice(0, 2).toLowerCase();
    });
    var match = null;
    for (var i = 0; i < preferred.length; i++) {
      if (preferred[i] === LANG) return;
      if (T.suggest[preferred[i]]) { match = preferred[i]; break; }
    }
    if (!match) return;
    var s = T.suggest[match];
    var bar = document.createElement('div');
    bar.className = 'toast lang-suggest is-shown';
    bar.setAttribute('role', 'region');
    bar.setAttribute('aria-label', s.text);
    bar.lang = match;
    bar.innerHTML =
      '<span class="lang-suggest-icon" aria-hidden="true"><svg viewBox="0 0 20 20" width="18" height="18"><circle cx="10" cy="10" r="7.25" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M2.9 10h14.2M10 2.75c2 2.1 3 4.5 3 7.25s-1 5.15-3 7.25M10 2.75c-2 2.1-3 4.5-3 7.25s1 5.15 3 7.25" fill="none" stroke="currentColor" stroke-width="1.5"/></svg></span>' +
      '<p class="toast-title">' + escapeHTML(s.text) + '</p>' +
      '<a class="btn btn-primary btn-small" href="' + escapeHTML(s.href) + '" hreflang="' + match + '">' + escapeHTML(s.action) + '</a>' +
      '<button type="button" class="wn-close" aria-label="' + escapeHTML(s.close) + '"><svg aria-hidden="true" viewBox="0 0 16 16" width="14" height="14"><path d="M3.5 3.5l9 9m0-9-9 9" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg></button>';
    bar.querySelector('a').addEventListener('click', function () { remember(match); });
    bar.querySelector('button').addEventListener('click', function () { remember(LANG); bar.remove(); });
    document.body.appendChild(bar);
  })();
})();
