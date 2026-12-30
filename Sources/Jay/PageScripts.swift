import WebKit

/// The only code Jay runs in pages. It lives in its own content world: pages cannot see or call it.
enum PageScripts {
    @MainActor static let world = WKContentWorld.world(name: "jay")

    @MainActor static func install(in c: WKUserContentController) {
        c.addUserScript(WKUserScript(source: signals, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        c.addUserScript(WKUserScript(source: reading, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
    }

    /// Sent from every frame: is something playing, has something been typed, what was right-clicked. Never what was typed.
    static let signals = #"""
    (() => {
      const post = m => { try { webkit.messageHandlers.jay.postMessage(m) } catch {} };
      const frame = Math.random().toString(36).slice(2);
      const playing = new Set(); let was = false;
      const media = () => {
        for (const m of playing) if (m.paused || m.ended || !m.isConnected) playing.delete(m);
        const now = [...playing].some(m => !m.muted && m.volume > 0);
        if (now !== was) { was = now; post({ kind: 'media', frame, playing: now }); }
      };
      for (const e of ['play', 'playing']) document.addEventListener(e, x => { if (x.target.pause) { playing.add(x.target); media(); } }, true);
      for (const e of ['pause', 'ended', 'emptied', 'volumechange']) document.addEventListener(e, () => setTimeout(media, 50), true);
      addEventListener('pagehide', () => { playing.clear(); media(); });
      let typed = false;
      document.addEventListener('input', e => {
        if (!e.isTrusted) return;
        const t = e.composedPath()[0] || e.target;
        const search = t.type === 'search' || t.getAttribute?.('role') === 'searchbox' || t.name === 'q';
        if (!typed || !search) { typed = true; post({ kind: 'typed', keep: !search }); }
      }, true);
      document.addEventListener('submit', () => post({ kind: 'submitted' }), true);
      document.addEventListener('contextmenu', e => {
        const path = e.composedPath(), link = path.find(n => n.tagName === 'A' && n.href), img = path.find(n => n.tagName === 'IMG');
        post({ kind: 'context', link: link ? String(link.href) : '', image: img ? (img.currentSrc || img.src) : '', selection: String(getSelection()).slice(0, 300) });
      }, true);
    })();
    """#

    static let reading = #"""
    (() => {
      const J = globalThis.__jay = {};
      const SKIP = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','NAV','ASIDE','INPUT','TEXTAREA','SELECT','OPTION','BUTTON','SVG','CANVAS','VIDEO','AUDIO','IFRAME','OBJECT','DIALOG','MENU']);
      const BLOCK = new Set(['P','DIV','LI','UL','OL','DL','DT','DD','H1','H2','H3','H4','H5','H6','TR','TABLE','PRE','BLOCKQUOTE','SECTION','ARTICLE','MAIN','FIGURE','FIGCAPTION','HR','DETAILS','SUMMARY','HEADER','FOOTER','ADDRESS']);
      const LIMIT = 200000;
      const skip = (el, inside) => {
        const t = el.tagName.toUpperCase();
        if (SKIP.has(t)) return true;
        if ((t === 'HEADER' || t === 'FOOTER') && !inside) return true;
        if (el.isContentEditable || el.getAttribute('aria-hidden') === 'true' || el.hidden) return true;
        const r = el.getAttribute('role');
        if (r === 'navigation' || r === 'banner' || r === 'contentinfo' || r === 'complementary' || r === 'textbox' || r === 'search') return true;
        return BLOCK.has(t) && el.checkVisibility && !el.checkVisibility();
      };
      const textOf = root => {
        let out = '';
        const inside = root !== document.body;
        const walk = n => {
          if (out.length > LIMIT) return;
          if (n.nodeType === 3) { out += n.nodeValue.replace(/\s+/g, ' '); return; }
          if (n.nodeType !== 1 && n.nodeType !== 11) return;
          let block = false;
          if (n.nodeType === 1) {
            const t = n.tagName.toUpperCase();
            if (t === 'BR') { out += '\n'; return; }
            if (skip(n, inside)) return;
            block = BLOCK.has(t);
            if (t === 'TD' || t === 'TH') out += ' ';
          }
          if (block) out += '\n';
          for (const c of (n.shadowRoot || n).childNodes) walk(c);
          if (block) out += '\n';
        };
        walk(root);
        return out;
      };
      const size = el => (el?.textContent || '').length;
      const root = () => {
        const arts = [...document.querySelectorAll('article')].filter(a => size(a) > 400);
        const main = document.querySelector('main, [role=main], #mw-content-text, #content');
        if (arts.length === 1) return arts[0];
        if (main && size(main) > 200) return main;
        return document.body;
      };
      const secretField = () => {
        if (document.querySelector('input[type=password], input[autocomplete^="cc-"], input[autocomplete~="one-time-code"], input[autocomplete~="current-password"], input[autocomplete~="new-password"]')) return true;
        for (const i of document.querySelectorAll('input')) if (/card.?(num|no\b)|cc.?num|cvv|cvc|security.?code|passwd|password|\biban\b/i.test(i.name + ' ' + i.id + ' ' + (i.getAttribute('aria-label') || '') + ' ' + i.placeholder)) return true;
        for (const f of document.querySelectorAll('iframe[title]')) if (/card number|secure card|payment/i.test(f.title) && f.offsetHeight > 4) return true;
        return false;
      };
      const meta = (...names) => { for (const n of names) { const m = document.querySelector(`meta[name="${n}"], meta[property="${n}"]`); if (m?.content) return m.content.trim(); } return ''; };
      J.look = () => {
        const icons = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')].map(l => ({ href: l.href, size: parseInt(l.sizes?.value) || (l.rel.includes('apple') ? 180 : 16), svg: /svg/.test(l.type + l.href) }));
        icons.sort((a, b) => Math.abs(a.size - 48) - Math.abs(b.size - 48));
        return { url: location.href, title: document.title, secret: secretField(), icon: icons[0]?.href || (location.protocol.startsWith('http') ? location.origin + '/favicon.ico' : ''), scroll: scrollY };
      };
      J.read = () => {
        const base = J.look();
        if (base.secret || !/html/.test(document.contentType)) return base;
        let r = root(), text = textOf(r);
        if (r !== document.body && text.trim().length < 200) { r = document.body; text = textOf(r); }
        return { ...base, text, headings: [...r.querySelectorAll('h1,h2,h3')].slice(0, 60).map(h => h.textContent.trim().replace(/\s+/g, ' ')).join('\n'),
          byline: meta('author', 'article:author').slice(0, 200), canonical: document.querySelector('link[rel=canonical]')?.href || '' };
      };
      J.blocks = () => {
        const r = root(), out = [];
        const pick = r.querySelectorAll('h1,h2,h3,h4,p,li,pre,blockquote,img,figcaption');
        for (const el of pick) {
          if (out.length > 1500) break;
          if (el.closest('nav,aside,button,form,dialog,[aria-hidden=true]') || (el.checkVisibility && !el.checkVisibility())) continue;
          const t = el.tagName.toLowerCase();
          if (t === 'img') { if (el.naturalWidth > 200 && /^https?:/.test(el.currentSrc || el.src)) out.push({ t, s: el.currentSrc || el.src, x: el.alt || '' }); continue; }
          if (t === 'p' && el.closest('blockquote,li')) continue;
          if (t === 'li' && el.querySelector('li')) continue;
          const x = t === 'pre' ? el.textContent : el.textContent.trim().replace(/\s+/g, ' ');
          if (x) out.push({ t, x });
        }
        return { title: document.title, byline: meta('author', 'article:author'), site: meta('og:site_name'), url: location.href, blocks: out };
      };
      // Finds a saved passage in the live page and marks it without touching the page's own elements.
      J.reveal = wanted => {
        const norm = s => s.toLowerCase().replace(/[\u2018\u2019]/g, "'").replace(/[\u201c\u201d]/g, '"');
        const nodes = []; let all = '', space = true;
        const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        const map = [];
        for (let n; (n = w.nextNode());) {
          const p = n.parentElement;
          if (!p || SKIP.has(p.tagName) || p.closest('script,style,noscript,textarea')) continue;
          const v = norm(n.nodeValue);
          for (let i = 0; i < v.length; i++) {
            const s = /\s/.test(v[i]);
            if (s && space) continue;
            all += s ? ' ' : v[i]; map.push([n, i]); space = s;
          }
          if (all.length > 600000) break;
        }
        const words = norm(wanted).replace(/\s+/g, ' ').trim().split(' ');
        let at = -1, len = 0;
        for (const n of [words.length, 14, 9, 6, 4]) {
          if (n > words.length) continue;
          for (let from = 0; from + n <= words.length && at < 0; from += Math.max(1, n >> 1)) {
            const s = words.slice(from, from + n).join(' ');
            if (s.length < 8) continue;
            at = all.indexOf(s); len = s.length;
          }
          if (at >= 0) break;
        }
        if (at < 0) return false;
        const range = document.createRange(), a = map[at], b = map[at + len - 1];
        range.setStart(a[0], a[1]); range.setEnd(b[0], b[1] + 1);
        try {
          CSS.highlights.set('jay-passage', new Highlight(range));
          if (!J.sheet) { J.sheet = new CSSStyleSheet(); J.sheet.replaceSync('::highlight(jay-passage){background-color:#ffd66b;color:#1b2233}'); document.adoptedStyleSheets = [...document.adoptedStyleSheets, J.sheet]; }
        } catch {}
        const box = range.getBoundingClientRect();
        let el = a[0].parentElement;
        el.scrollIntoView({ block: 'center', behavior: 'instant' });
        const now = range.getBoundingClientRect();
        if (now.top < 0 || now.bottom > innerHeight) scrollBy(0, now.top - innerHeight / 3);
        return true;
      };
      J.unmark = () => { try { CSS.highlights.delete('jay-passage') } catch {} };
      // Single-page apps change text without a page load. Say so, at most every few seconds.
      let timer = 0, last = 0;
      const changed = () => { clearTimeout(timer); timer = setTimeout(() => { last = Date.now(); try { webkit.messageHandlers.jay.postMessage({ kind: 'changed' }) } catch {} }, Math.max(1500, 8000 - (Date.now() - last))); };
      if (document.body) new MutationObserver(list => { for (const m of list) if (m.addedNodes.length) { changed(); break; } }).observe(document.body, { childList: true, subtree: true });
    })();
    """#
}
