import Foundation
import JavaScriptCore

/// What `pm.visualizer.set(template, data)` left behind: the template, its data and the page made from them.
public struct Visualization: Codable, Equatable, Sendable {
    public var template: String
    /// `data` as JSON ("null" when none was given).
    public var data: String
    /// The whole page shown in the Visualize tab.
    public var html: String
    /// A template error (unclosed block, bad helper…): shown instead of the page.
    public var error: String?
    public init(template: String, data: String, html: String, error: String? = nil) {
        self.template = template; self.data = data; self.html = html; self.error = error
    }
}

/// Postman's Visualizer: Handlebars templates rendered with our own small renderer (no download, works offline).
public enum Visualizer {
    /// Renders outside a script run (tests, previews). Inside scripts the same JavaScript runs in the script context.
    public static func render(template: String, dataJSON: String) -> Visualization {
        guard let ctx = JSContext() else { return Visualization(template: template, data: dataJSON, html: "", error: "No JavaScript") }
        ctx.evaluateScript(visualizerRendererJS)
        let out = ctx.objectForKeyedSubscript("__visualize")?.call(withArguments: [template, dataJSON])?.toString() ?? ""
        struct Out: Decodable { var html: String; var error: String? }
        guard let o = try? JSONDecoder().decode(Out.self, from: Data(out.utf8)) else {
            return Visualization(template: template, data: dataJSON, html: "", error: "Could not render the template")
        }
        return Visualization(template: template, data: dataJSON, html: o.html, error: o.error)
    }

    /// Just the template's output, without the page around it (for tests).
    public static func renderBody(template: String, dataJSON: String) -> (String, String?) {
        guard let ctx = JSContext() else { return ("", "No JavaScript") }
        ctx.evaluateScript(visualizerRendererJS)
        let r = ctx.objectForKeyedSubscript("__hbsRender")?.call(withArguments: [template, dataJSON])?.toString() ?? ""
        struct Out: Decodable { var html: String; var error: String? }
        let o = try? JSONDecoder().decode(Out.self, from: Data(r.utf8))
        return (o?.html ?? "", o?.error)
    }
}

/// A Handlebars subset as Postman's Visualizer uses it: {{a.b}}, {{{raw}}}, {{!comments}}, `~` whitespace control,
/// #each (arrays and objects; @index @key @first @last), #if / #unless / #with with {{else}}, `../` and @root paths,
/// `this`, lookup, string / number / boolean literals, and HTML escaping like Handlebars.
/// `__visualize(template, dataJSON)` returns `{html, error}` with `html` the full page (data reachable via pm.getData).
let visualizerRendererJS = ##"""
(function (G) {
  'use strict';
  function HbsError(msg) { this.message = msg; }

  // ---------- parse ----------
  function tokenize(src) {
    const out = [];
    let i = 0;
    while (i < src.length) {
      const open = src.indexOf('{{', i);
      if (open < 0) { out.push({ t: 'text', v: src.slice(i) }); break; }
      if (open > i) out.push({ t: 'text', v: src.slice(i, open) });
      // {{!-- long comment --}}
      if (src.startsWith('{{!--', open) || src.startsWith('{{~!--', open)) {
        const end = src.indexOf('--}}', open);
        if (end < 0) throw new HbsError('Unclosed comment');
        const close = src.indexOf('}}', end) + 2;
        out.push({ t: 'comment', l: src[open + 2] === '~', r: src[close - 3] === '~' });
        i = close; continue;
      }
      const triple = src.startsWith('{{{', open) || src.startsWith('{{~{', open);
      const closer = triple ? '}}}' : '}}';
      let close = src.indexOf(closer, open + 2);
      if (close < 0) throw new HbsError('Unclosed {{ at position ' + open);
      // "}}}" when the inner text ends with "}" + "}}"
      let inner = src.slice(open + 2, close);
      let end = close + closer.length;
      if (triple && src[close - 1] === '~') { /* {{{x~}}} */ }
      let l = false, r = false;
      if (inner.startsWith('~')) { l = true; inner = inner.slice(1); }
      if (triple) { inner = inner.replace(/^\{/, ''); }
      if (inner.endsWith('~')) { r = true; inner = inner.slice(0, -1); }
      if (triple && src.startsWith('~}}}', close - 1)) { r = true; }
      inner = inner.trim();
      if (triple) { out.push({ t: 'raw', v: inner, l, r }); i = end; continue; }
      const c = inner[0];
      if (c === '!') out.push({ t: 'comment', l, r });
      else if (c === '#') out.push({ t: 'open', v: inner.slice(1).trim(), l, r });
      else if (c === '/') out.push({ t: 'close', v: inner.slice(1).trim(), l, r });
      else if (c === '^' && inner.length === 1) out.push({ t: 'else', l, r });
      else if (inner === 'else') out.push({ t: 'else', l, r });
      else if (c === '&') out.push({ t: 'raw', v: inner.slice(1).trim(), l, r });
      else out.push({ t: 'var', v: inner, l, r });
      i = end;
    }
    // ~ trims whitespace on that side
    for (let k = 0; k < out.length; k++) {
      const tk = out[k];
      if (tk.t === 'text') continue;
      if (tk.l && k > 0 && out[k - 1].t === 'text') out[k - 1].v = out[k - 1].v.replace(/\s+$/, '');
      if (tk.r && k + 1 < out.length && out[k + 1].t === 'text') out[k + 1].v = out[k + 1].v.replace(/^\s+/, '');
    }
    return out;
  }

  function splitArgs(s) {
    const args = []; let i = 0;
    while (i < s.length) {
      while (i < s.length && /\s/.test(s[i])) i++;
      if (i >= s.length) break;
      if (s[i] === '"' || s[i] === "'") {
        const q = s[i]; let j = i + 1;
        while (j < s.length && s[j] !== q) j++;
        args.push({ lit: s.slice(i + 1, j) }); i = j + 1;
      } else {
        let j = i; while (j < s.length && !/\s/.test(s[j])) j++;
        const w = s.slice(i, j); i = j;
        if (/^-?\d+(\.\d+)?$/.test(w)) args.push({ lit: Number(w) });
        else if (w === 'true' || w === 'false') args.push({ lit: w === 'true' });
        else if (w === 'null' || w === 'undefined') args.push({ lit: null });
        else if (w.indexOf('=') > 0) { const k = w.slice(0, w.indexOf('=')); const v = splitArgs(w.slice(w.indexOf('=') + 1))[0]; args.push({ hash: k, val: v }); }
        else args.push({ path: w });
      }
    }
    return args;
  }

  function parse(tokens) {
    const root = { kids: [] };
    const stack = [{ node: root, list: root.kids }];
    for (const tk of tokens) {
      const top = stack[stack.length - 1];
      if (tk.t === 'text') top.list.push({ k: 'text', v: tk.v });
      else if (tk.t === 'comment') {}
      else if (tk.t === 'var' || tk.t === 'raw') {
        const a = splitArgs(tk.v);
        top.list.push({ k: 'var', raw: tk.t === 'raw', name: a[0] && a[0].path, args: a });
      } else if (tk.t === 'open') {
        const a = splitArgs(tk.v);
        const name = a.length && a[0].path;
        if (!name) throw new HbsError('Bad block {{#' + tk.v + '}}');
        const node = { k: 'block', name, args: a.slice(1), kids: [], inverse: [] };
        top.list.push(node);
        stack.push({ node, list: node.kids });
      } else if (tk.t === 'else') {
        if (stack.length < 2) throw new HbsError('{{else}} outside a block');
        top.list = top.node.inverse;
      } else if (tk.t === 'close') {
        if (stack.length < 2) throw new HbsError('{{/' + tk.v + '}} without an opening block');
        if (top.node.name !== tk.v) throw new HbsError('{{#' + top.node.name + '}} closed by {{/' + tk.v + '}}');
        stack.pop();
      }
    }
    if (stack.length > 1) throw new HbsError('{{#' + stack[stack.length - 1].node.name + '}} is not closed');
    return root.kids;
  }

  // ---------- render ----------
  const ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#x27;', '`': '&#x60;', '=': '&#x3D;' };
  function toText(v) {
    if (v === null || v === undefined) return '';
    if (typeof v === 'object' && !Array.isArray(v)) return '[object Object]';
    return String(v);
  }
  function escape(v) { return toText(v).replace(/[&<>"'`=]/g, c => ESC[c]); }
  function empty(v) { return !v || (Array.isArray(v) && v.length === 0); }

  // frame: { ctx, data: {@index…}, parent: frame, root }
  function resolve(path, f) {
    if (path === 'this' || path === '.') return f.ctx;
    if (path[0] === '@') {
      let rest = path.slice(1), ups = 0;
      while (rest.startsWith('../')) { rest = rest.slice(3); ups++; }
      const parts = rest.split(/[./]/);
      if (parts[0] === 'root') return dig(f.root, parts.slice(1));
      // the nearest block with @data, then one block further out per ../
      let fr = f; while (fr && !fr.data) fr = fr.parent;
      for (; ups > 0 && fr; ups--) { fr = fr.parent; while (fr && !fr.data) fr = fr.parent; }
      while (fr && !(fr.data && parts[0] in fr.data)) fr = fr.parent;
      return fr ? dig(fr.data[parts[0]], parts.slice(1)) : undefined;
    }
    let fr = f;
    while (path.startsWith('../')) { path = path.slice(3); fr = fr.parent || fr; }
    if (path.startsWith('this.') || path.startsWith('this/')) path = path.slice(5);
    if (path === 'this' || path === '') return fr.ctx;
    return dig(fr.ctx, path.split(/[./]/));
  }
  function dig(v, parts) {
    for (const p of parts) {
      if (p === '') continue;
      if (v === null || v === undefined) return undefined;
      const key = p.replace(/^\[|\]$/g, '');
      v = v[key];
    }
    return v;
  }
  function argValue(a, f) {
    if ('lit' in a) return a.lit;
    if ('path' in a) return resolve(a.path, f);
    return undefined;
  }
  function frame(ctx, parent, data) { return { ctx, parent, data: data || null, root: parent ? parent.root : ctx }; }

  function run(nodes, f) {
    let s = '';
    for (const n of nodes) {
      if (n.k === 'text') s += n.v;
      else if (n.k === 'var') {
        let v;
        if (n.name === 'lookup' && n.args.length >= 3) { const o = argValue(n.args[1], f); const k = argValue(n.args[2], f); v = o === null || o === undefined ? undefined : o[k]; }
        else if (n.name === 'log') v = '';
        else v = n.args.length ? argValue(n.args[0], f) : undefined;
        if (typeof v === 'function') v = v.call(f.ctx);
        s += n.raw ? toText(v) : escape(v);
      } else if (n.k === 'block') s += block(n, f);
    }
    return s;
  }

  function block(n, f) {
    const v = n.args.length ? argValue(n.args[0], f) : undefined;
    const hash = {}; n.args.forEach(a => { if (a.hash) hash[a.hash] = argValue(a.val, f); });
    switch (n.name) {
      case 'if': return (empty(v) && !(hash.includeZero && v === 0)) ? run(n.inverse, f) : run(n.kids, f);
      case 'unless': return empty(v) ? run(n.kids, f) : run(n.inverse, f);
      case 'with': return empty(v) ? run(n.inverse, f) : run(n.kids, frame(v, f));
      case 'each': {
        if (v === null || v === undefined || typeof v !== 'object') return run(n.inverse, f);
        const keys = Array.isArray(v) ? v.map((_, i) => i) : Object.keys(v);
        if (!keys.length) return run(n.inverse, f);
        let s = '';
        keys.forEach((k, i) => {
          s += run(n.kids, frame(v[k], f, { index: i, key: k, first: i === 0, last: i === keys.length - 1 }));
        });
        return s;
      }
      default: {
        // Mustache-style section on a value: {{#list}}…{{/list}}
        const sv = resolve(n.name, f);
        if (Array.isArray(sv)) return sv.length ? sv.map((x, i) => run(n.kids, frame(x, f, { index: i, first: i === 0, last: i === sv.length - 1 }))).join('') : run(n.inverse, f);
        if (empty(sv)) return run(n.inverse, f);
        return run(n.kids, typeof sv === 'object' ? frame(sv, f) : f);
      }
    }
  }

  function render(template, data) { return run(parse(tokenize(String(template))), frame(data, null)); }

  G.__hbsRender = function (template, dataJSON) {
    try { return JSON.stringify({ html: render(template, JSON.parse(dataJSON)), error: null }); }
    catch (e) { return JSON.stringify({ html: '', error: e instanceof HbsError ? e.message : String(e && e.message || e) }); }
  };

  // Matches Postix's palette in both themes.
  const STYLE = ':root{color-scheme:light dark}' +
    'body{font:13px -apple-system,BlinkMacSystemFont,"Segoe UI",system-ui,sans-serif;margin:12px;color:#1d1d1f;background:#fff}' +
    'table{border-collapse:collapse}th,td{border:1px solid #e2e2e7;padding:5px 9px;text-align:left}th{background:#f6f6f8;font-weight:600}' +
    'a{color:#2f6fed}' +
    '@media (prefers-color-scheme:dark){body{color:#e8e8ea;background:#212226}th,td{border-color:#3d3e46}th{background:#26272c}a{color:#6b9bff}}';

  // The whole page: our base style, then pm.getData for the template's own scripts, then the template's output.
  G.__visualize = function (template, dataJSON) {
    const r = JSON.parse(G.__hbsRender(template, dataJSON));
    if (r.error) return JSON.stringify(r);
    const safe = String(dataJSON).split('</').join('<\\/').split(String.fromCharCode(0x2028)).join('\\u2028').split(String.fromCharCode(0x2029)).join('\\u2029');
    const head = '<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><style>' + STYLE + '</style>' +
      '<script>(function(){var d=' + safe + ';window.pm={getData:function(cb){cb(null,d);}};})();</script></head><body>';
    return JSON.stringify({ html: head + r.html + '</body></html>', error: null });
  };
})(this);
"""##
