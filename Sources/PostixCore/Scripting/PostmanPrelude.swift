// The Postman-compatible sandbox: `pm`, chai-style `pm.expect`, legacy `tests[...]` / `postman.*`,
// CryptoJS subset, btoa/atob, setTimeout. Native helpers come from Swift as `__native`.
let postmanPrelude = ##"""
(function (G) {
  'use strict';
  const N = G.__native;
  const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;

  // ---------- helpers ----------
  function str(v) {
    if (v === undefined || v === null) return '';
    if (typeof v === 'string') return v;
    if (typeof v === 'object') { try { return JSON.stringify(v); } catch (e) { return String(v); } }
    return String(v);
  }
  function fmt(v) {
    if (typeof v === 'string') return "'" + v + "'";
    if (v === undefined) return 'undefined';
    if (typeof v === 'function') return '[Function' + (v.name ? ' ' + v.name : '') + ']';
    if (typeof v === 'number' && isNaN(v)) return 'NaN';
    if (v instanceof RegExp) return String(v);
    try { const s = JSON.stringify(v); return s === undefined ? String(v) : s; } catch (e) { return String(v); }
  }
  function typeOf(v) {
    if (v === null) return 'null';
    if (Array.isArray(v)) return 'array';
    if (v instanceof RegExp) return 'regexp';
    if (v instanceof Date) return 'date';
    if (v instanceof Error) return 'error';
    return typeof v;
  }
  function deepEqual(a, b) {
    if (a === b) return true;
    if (typeof a === 'number' && typeof b === 'number' && isNaN(a) && isNaN(b)) return true;
    if (a instanceof Date && b instanceof Date) return a.getTime() === b.getTime();
    if (typeof a !== 'object' || typeof b !== 'object' || a === null || b === null) return false;
    if (Array.isArray(a) !== Array.isArray(b)) return false;
    const ka = Object.keys(a), kb = Object.keys(b);
    if (ka.length !== kb.length) return false;
    return ka.every(k => Object.prototype.hasOwnProperty.call(b, k) && deepEqual(a[k], b[k]));
  }
  function getPath(obj, path) {
    const parts = String(path).replace(/\[(\w+)\]/g, '.$1').split('.').filter(p => p.length);
    let cur = obj;
    for (const p of parts) {
      if (cur === null || cur === undefined || !(typeof cur === 'object' || typeof cur === 'string') || !(p in Object(cur))) return { found: false };
      cur = cur[p];
    }
    return { found: true, value: cur };
  }

  // ---------- chai-style expect ----------
  class AssertionError extends Error { constructor(m) { super(m); this.name = 'AssertionError'; } }

  function Assertion(obj, msg, flags) {
    this._obj = obj; this._msg = msg; this._f = flags || {};
  }
  const A = Assertion.prototype;
  A._assert = function (cond, pos, neg) {
    const ok = this._f.negate ? !cond : !!cond;
    if (!ok) throw new AssertionError((this._msg ? this._msg + ': ' : '') + (this._f.negate ? neg : pos));
    return this;
  };
  A._subject = function () { return this._f.doLength ? (this._obj == null ? undefined : this._obj.length) : this._obj; };
  ['to', 'be', 'been', 'is', 'that', 'which', 'and', 'has', 'have', 'with', 'at', 'of', 'same', 'but', 'does', 'still', 'also']
    .forEach(c => Object.defineProperty(A, c, { get() { return this; } }));
  function flag(name, value) { Object.defineProperty(A, name, { get() { this._f[name] = value === undefined ? true : value; return this; } }); }
  Object.defineProperty(A, 'not', { get() { this._f.negate = !this._f.negate; return this; } });
  flag('deep'); flag('nested'); flag('own'); flag('any'); flag('all'); flag('ordered');
  function chainable(name, method, chain) {
    Object.defineProperty(A, name, {
      get() {
        const self = this;
        if (chain) chain.call(self);
        const fn = function () { return method.apply(self, arguments); };
        Object.setPrototypeOf(fn, self);
        return fn;
      }
    });
  }
  function getter(name, check) { Object.defineProperty(A, name, { get() { check.call(this); return this; } }); }

  function equal(v, m) {
    if (m) this._msg = m;
    const o = this._subject();
    if (this._f.deep) return this._assert(deepEqual(o, v), 'expected ' + fmt(o) + ' to deeply equal ' + fmt(v), 'expected ' + fmt(o) + ' to not deeply equal ' + fmt(v));
    return this._assert(o === v, 'expected ' + fmt(o) + ' to equal ' + fmt(v), 'expected ' + fmt(o) + ' to not equal ' + fmt(v));
  }
  A.equal = A.equals = A.eq = equal;
  A.eql = A.eqls = function (v, m) { if (m) this._msg = m; const o = this._subject(); return this._assert(deepEqual(o, v), 'expected ' + fmt(o) + ' to deeply equal ' + fmt(v), 'expected ' + fmt(o) + ' to not deeply equal ' + fmt(v)); };
  function cmp(word, test) {
    return function (n, m) {
      if (m) this._msg = m;
      const o = this._subject();
      const what = this._f.doLength ? 'expected ' + fmt(this._obj) + ' to have a length ' : 'expected ' + fmt(o) + ' to be ';
      return this._assert(test(o, n), what + word + ' ' + fmt(n), what.replace(' to ', ' to not ').replace(' to not have', ' to not have') + word + ' ' + fmt(n));
    };
  }
  A.above = A.gt = A.greaterThan = cmp('above', (o, n) => o > n);
  A.below = A.lt = A.lessThan = cmp('below', (o, n) => o < n);
  A.least = A.gte = A.greaterThanOrEqual = cmp('at least', (o, n) => o >= n);
  A.most = A.lte = A.lessThanOrEqual = cmp('at most', (o, n) => o <= n);
  A.within = function (a, b, m) { if (m) this._msg = m; const o = this._subject(); return this._assert(o >= a && o <= b, 'expected ' + fmt(o) + ' to be within ' + a + '..' + b, 'expected ' + fmt(o) + ' to not be within ' + a + '..' + b); };
  A.closeTo = A.approximately = function (e, d, m) { if (m) this._msg = m; const o = this._obj; return this._assert(Math.abs(o - e) <= d, 'expected ' + fmt(o) + ' to be close to ' + e + ' +/- ' + d, 'expected ' + fmt(o) + ' not to be close to ' + e + ' +/- ' + d); };
  function typeCheck(t, m) {
    if (m) this._msg = m;
    t = String(t).toLowerCase();
    const o = this._obj;
    const art = /^[aeiou]/.test(t) ? 'an ' : 'a ';
    return this._assert(typeOf(o) === t, 'expected ' + fmt(o) + ' to be ' + art + t, 'expected ' + fmt(o) + ' not to be ' + art + t);
  }
  chainable('a', typeCheck); chainable('an', typeCheck);
  function include(v, m) {
    if (m) this._msg = m;
    const o = this._obj;
    let ok;
    if (typeof o === 'string') ok = o.indexOf(v) !== -1;
    else if (Array.isArray(o)) ok = this._f.deep ? o.some(x => deepEqual(x, v)) : o.indexOf(v) !== -1;
    else if (o && typeof o === 'object' && v && typeof v === 'object') ok = Object.keys(v).every(k => this._f.deep ? deepEqual(o[k], v[k]) : o[k] === v[k]);
    else if (o && typeof o === 'object') ok = Object.prototype.hasOwnProperty.call(o, v);
    else ok = false;
    return this._assert(ok, 'expected ' + fmt(o) + ' to include ' + fmt(v), 'expected ' + fmt(o) + ' to not include ' + fmt(v));
  }
  const setContains = function () { this._f.contains = true; };
  chainable('include', include, setContains); chainable('includes', include, setContains);
  chainable('contain', include, setContains); chainable('contains', include, setContains);
  function lengthOf(n, m) {
    if (m) this._msg = m;
    const len = this._obj == null ? undefined : this._obj.length;
    return this._assert(len === n, 'expected ' + fmt(this._obj) + ' to have a length of ' + n + ' but got ' + len, 'expected ' + fmt(this._obj) + ' to not have a length of ' + n);
  }
  chainable('length', lengthOf, function () { this._f.doLength = true; });
  A.lengthOf = lengthOf;
  A.property = function (name, val, m) {
    if (m) this._msg = m;
    const o = this._obj;
    let found, value;
    if (this._f.nested) { const r = getPath(o, name); found = r.found; value = r.value; }
    else if (this._f.own) { found = o != null && Object.prototype.hasOwnProperty.call(o, name); value = found ? o[name] : undefined; }
    else { found = o != null && (name in Object(o)); value = found ? o[name] : undefined; }
    if (arguments.length > 1 && val !== undefined) {
      const same = this._f.deep ? deepEqual(value, val) : value === val;
      this._assert(found && same, 'expected ' + fmt(o) + ' to have property ' + fmt(name) + ' of ' + fmt(val) + ', but got ' + fmt(value),
        'expected ' + fmt(o) + ' to not have property ' + fmt(name) + ' of ' + fmt(val));
    } else {
      this._assert(found, 'expected ' + fmt(o) + ' to have property ' + fmt(name), 'expected ' + fmt(o) + ' to not have property ' + fmt(name));
    }
    return this._f.negate ? this : new Assertion(value, this._msg, {});
  };
  A.ownProperty = A.haveOwnProperty = function (name, val, m) { this._f.own = true; return A.property.apply(this, arguments); };
  A.nestedProperty = function () { this._f.nested = true; return A.property.apply(this, arguments); };
  A.keys = A.key = function () {
    let keys = Array.prototype.slice.call(arguments);
    if (keys.length === 1 && Array.isArray(keys[0])) keys = keys[0];
    else if (keys.length === 1 && keys[0] && typeof keys[0] === 'object') keys = Object.keys(keys[0]);
    const actual = this._obj && typeof this._obj === 'object' ? Object.keys(this._obj) : [];
    let ok;
    if (this._f.any) ok = keys.some(k => actual.indexOf(k) !== -1);
    else if (this._f.contains) ok = keys.every(k => actual.indexOf(k) !== -1);
    else ok = keys.length === actual.length && keys.every(k => actual.indexOf(k) !== -1);
    return this._assert(ok, 'expected ' + fmt(this._obj) + ' to have keys ' + fmt(keys), 'expected ' + fmt(this._obj) + ' to not have keys ' + fmt(keys));
  };
  A.members = function (list, m) {
    if (m) this._msg = m;
    const o = Array.isArray(this._obj) ? this._obj : [];
    const has = (arr, x) => this._f.deep ? arr.some(y => deepEqual(x, y)) : arr.indexOf(x) !== -1;
    let ok;
    if (this._f.contains) ok = list.every(x => has(o, x));
    else if (this._f.ordered) ok = o.length === list.length && o.every((x, i) => this._f.deep ? deepEqual(x, list[i]) : x === list[i]);
    else ok = o.length === list.length && list.every(x => has(o, x)) && o.every(x => has(list, x));
    return this._assert(ok, 'expected ' + fmt(o) + ' to have the same members as ' + fmt(list), 'expected ' + fmt(o) + ' to not have the same members as ' + fmt(list));
  };
  A.oneOf = function (list, m) { if (m) this._msg = m; const o = this._obj; return this._assert(list.some(x => this._f.deep ? deepEqual(x, o) : x === o), 'expected ' + fmt(o) + ' to be one of ' + fmt(list), 'expected ' + fmt(o) + ' to not be one of ' + fmt(list)); };
  A.match = A.matches = function (re, m) { if (m) this._msg = m; return this._assert(re.test(this._obj), 'expected ' + fmt(this._obj) + ' to match ' + re, 'expected ' + fmt(this._obj) + ' not to match ' + re); };
  A.string = function (s, m) { if (m) this._msg = m; return this._assert(String(this._obj).indexOf(s) !== -1, 'expected ' + fmt(this._obj) + ' to contain ' + fmt(s), 'expected ' + fmt(this._obj) + ' to not contain ' + fmt(s)); };
  A.instanceOf = A.instanceof = function (C, m) { if (m) this._msg = m; return this._assert(this._obj instanceof C, 'expected ' + fmt(this._obj) + ' to be an instance of ' + (C && C.name), 'expected ' + fmt(this._obj) + ' to not be an instance of ' + (C && C.name)); };
  A.satisfy = A.satisfies = function (fn, m) { if (m) this._msg = m; return this._assert(fn(this._obj), 'expected ' + fmt(this._obj) + ' to satisfy ' + fmt(fn), 'expected ' + fmt(this._obj) + ' to not satisfy ' + fmt(fn)); };
  A.throw = A.throws = A.Throw = function (expected, m) {
    if (m) this._msg = m;
    let thrown = null;
    try { this._obj(); } catch (e) { thrown = e; }
    let ok = thrown !== null;
    if (ok && expected !== undefined) {
      if (typeof expected === 'string') ok = String(thrown && thrown.message).indexOf(expected) !== -1;
      else if (expected instanceof RegExp) ok = expected.test(String(thrown && thrown.message));
      else if (typeof expected === 'function') ok = thrown instanceof expected;
    }
    return this._assert(ok, 'expected ' + fmt(this._obj) + ' to throw' + (expected !== undefined ? ' ' + fmt(expected) : ''), 'expected ' + fmt(this._obj) + ' to not throw');
  };
  getter('ok', function () { this._assert(!!this._obj, 'expected ' + fmt(this._obj) + ' to be truthy', 'expected ' + fmt(this._obj) + ' to be falsy'); });
  getter('true', function () { this._assert(this._obj === true, 'expected ' + fmt(this._obj) + ' to be true', 'expected ' + fmt(this._obj) + ' to be false'); });
  getter('false', function () { this._assert(this._obj === false, 'expected ' + fmt(this._obj) + ' to be false', 'expected ' + fmt(this._obj) + ' to be true'); });
  getter('null', function () { this._assert(this._obj === null, 'expected ' + fmt(this._obj) + ' to be null', 'expected ' + fmt(this._obj) + ' not to be null'); });
  getter('undefined', function () { this._assert(this._obj === undefined, 'expected ' + fmt(this._obj) + ' to be undefined', 'expected ' + fmt(this._obj) + ' not to be undefined'); });
  getter('NaN', function () { this._assert(typeof this._obj === 'number' && isNaN(this._obj), 'expected ' + fmt(this._obj) + ' to be NaN', 'expected ' + fmt(this._obj) + ' not to be NaN'); });
  getter('exist', function () { this._assert(this._obj !== null && this._obj !== undefined, 'expected ' + fmt(this._obj) + ' to exist', 'expected ' + fmt(this._obj) + ' to not exist'); });
  getter('empty', function () {
    const o = this._obj;
    const e = typeof o === 'string' || Array.isArray(o) ? o.length === 0 : (o && typeof o === 'object' ? Object.keys(o).length === 0 : false);
    this._assert(e, 'expected ' + fmt(o) + ' to be empty', 'expected ' + fmt(o) + ' not to be empty');
  });

  function expect(v, m) { return new Assertion(v, m); }
  expect.fail = function (a, b, m) { throw new AssertionError(arguments.length === 1 ? String(a) : (m || ('expected ' + fmt(a) + ' to equal ' + fmt(b)))); };

  // ---------- Postman objects ----------
  function parseHeader(h, v) {
    if (typeof h === 'string' && v !== undefined) return { key: h, value: str(v) };
    if (typeof h === 'string') { const i = h.indexOf(':'); return i < 0 ? { key: h.trim(), value: '' } : { key: h.slice(0, i).trim(), value: h.slice(i + 1).trim() }; }
    return { key: String(h.key !== undefined ? h.key : h.name), value: str(h.value) };
  }
  class HeaderList {
    constructor(list) { this._h = (list || []).map(h => ({ key: String(h.name !== undefined ? h.name : h.key), value: String(h.value) })); }
    _i(name) { const n = String(name).toLowerCase(); return this._h.findIndex(h => h.key.toLowerCase() === n); }
    get(name) { const i = this._i(name); return i < 0 ? undefined : this._h[i].value; }
    one(name) { const i = this._i(name); return i < 0 ? undefined : { key: this._h[i].key, value: this._h[i].value }; }
    has(name, value) { const i = this._i(name); return i >= 0 && (value === undefined || this._h[i].value === String(value)); }
    add(h, v) { this._h.push(parseHeader(h, v)); }
    append(h, v) { this.add(h, v); }
    upsert(h, v) { const p = parseHeader(h, v); const i = this._i(p.key); if (i < 0) this._h.push(p); else this._h[i].value = p.value; }
    remove(name) {
      if (typeof name === 'function') { this._h = this._h.filter(h => !name(h)); return; }
      const n = String(typeof name === 'object' ? name.key : name).toLowerCase();
      this._h = this._h.filter(h => h.key.toLowerCase() !== n);
    }
    clear() { this._h = []; }
    count() { return this._h.length; }
    all() { return this._h.map(h => ({ key: h.key, value: h.value })); }
    toObject() { const o = {}; this._h.forEach(h => { o[h.key] = h.value; }); return o; }
    toJSON() { return this.all(); }
    each(fn) { this.all().forEach(fn); }
    map(fn) { return this.all().map(fn); }
    filter(fn) { return this.all().filter(fn); }
    find(fn) { return this.all().find(fn); }
    reduce(fn, acc) { return this.all().reduce(fn, acc); }
    idx(i) { return this.all()[i]; }
    toString() { return this._h.map(h => h.key + ': ' + h.value).join('\n'); }
    [Symbol.iterator]() { return this.all()[Symbol.iterator](); }
    _native() { return this._h.map(h => ({ name: h.key, value: h.value })); }
  }
  class QueryList {
    constructor(url) { this._url = url; }
    get _q() { return this._url._query; }
    get(k) { const p = this._q.find(q => q.key === k); return p ? p.value : undefined; }
    has(k) { return this._q.some(q => q.key === k); }
    add(p) { this._q.push(typeof p === 'string' ? splitPair(p) : { key: String(p.key), value: p.value === null || p.value === undefined ? null : str(p.value) }); }
    upsert(p) { const n = typeof p === 'string' ? splitPair(p) : { key: String(p.key), value: str(p.value) }; const e = this._q.find(q => q.key === n.key); if (e) e.value = n.value; else this._q.push(n); }
    remove(k) { const key = typeof k === 'object' ? k.key : k; this._url._query = this._q.filter(q => typeof k === 'function' ? !k(q) : q.key !== key); }
    clear() { this._url._query = []; }
    count() { return this._q.length; }
    all() { return this._q.map(q => ({ key: q.key, value: q.value })); }
    toObject() { const o = {}; this._q.forEach(q => { o[q.key] = q.value; }); return o; }
    each(fn) { this.all().forEach(fn); }
    map(fn) { return this.all().map(fn); }
    filter(fn) { return this.all().filter(fn); }
    toString() { return this._url.getQueryString(); }
    [Symbol.iterator]() { return this.all()[Symbol.iterator](); }
  }
  function splitPair(s) { const i = s.indexOf('='); return i < 0 ? { key: s, value: null } : { key: s.slice(0, i), value: s.slice(i + 1) }; }
  class Url {
    constructor(s) { this.update(s); }
    update(s) {
      s = typeof s === 'object' && s !== null ? String(s.raw !== undefined ? s.raw : s) : String(s);
      let hash = '';
      const h = s.indexOf('#'); if (h >= 0) { hash = s.slice(h + 1); s = s.slice(0, h); }
      const q = s.indexOf('?');
      this._base = q < 0 ? s : s.slice(0, q);
      this._query = q < 0 || q === s.length - 1 ? [] : s.slice(q + 1).split('&').filter(x => x.length).map(splitPair);
      this.hash = hash;
    }
    get query() { return new QueryList(this); }
    get protocol() { const m = /^([a-z][a-z0-9+.-]*):\/\//i.exec(this._base); return m ? m[1] : undefined; }
    _hostPart() { return this._base.replace(/^[a-z][a-z0-9+.-]*:\/\//i, '').split('/')[0]; }
    get host() { return this._hostPart().split('@').pop().split(':')[0].split('.'); }
    get port() { const p = this._hostPart().split('@').pop().split(':')[1]; return p; }
    get path() { const rest = this._base.replace(/^[a-z][a-z0-9+.-]*:\/\//i, '').split('/').slice(1); return rest; }
    getHost() { return this.host.join('.'); }
    getPath() { return '/' + this.path.join('/'); }
    getQueryString() { return this._query.map(q => q.value === null ? q.key : q.key + '=' + q.value).join('&'); }
    getPathWithQuery() { const qs = this.getQueryString(); return this.getPath() + (qs ? '?' + qs : ''); }
    getRemote() { return this._hostPart().split('@').pop(); }
    addQueryParams(p) { (typeof p === 'string' ? p.split('&').map(splitPair) : [].concat(p)).forEach(x => this.query.add(x)); }
    removeQueryParams(p) { [].concat(p).forEach(k => this.query.remove(typeof k === 'object' ? k.key : k)); }
    toString() { const qs = this.getQueryString(); return this._base + (qs ? '?' + qs : '') + (this.hash ? '#' + this.hash : ''); }
    toJSON() { return this.toString(); }
  }
  function makeRequest(r) {
    let url = new Url(r.url);
    const req = {
      method: r.method,
      headers: new HeaderList(r.headers),
      body: makeBody(r.body),
      get url() { return url; },
      set url(v) { url = v instanceof Url ? v : new Url(v); },
      addHeader(h, v) { this.headers.add(h, v); },
      upsertHeader(h, v) { this.headers.upsert(h, v); },
      removeHeader(n) { this.headers.remove(n); },
      toJSON() { return { url: url.toString(), method: this.method, header: this.headers.all(), body: this.body.toJSON() }; },
    };
    return req;
  }
  function makeBody(text) {
    return {
      mode: 'raw',
      raw: text === null || text === undefined ? '' : text,
      _orig: text,
      update(v) { if (typeof v === 'string') this.raw = v; else if (v && typeof v === 'object') { if (v.raw !== undefined) this.raw = str(v.raw); if (v.mode) this.mode = v.mode; } },
      isEmpty() { return !this.raw; },
      toString() { return this.raw; },
      toJSON() { return { mode: this.mode, raw: this.raw }; },
    };
  }
  function nativeRequest(req) {
    const raw = typeof req.body === 'string' ? req.body : (req.body ? str(req.body.raw) : '');
    const body = (req.body && req.body._orig === null && raw === '') ? null : raw;
    return { url: req.url.toString(), method: String(req.method || 'GET').toUpperCase(), headers: req.headers._native(), body: body };
  }
  function parseCookies(headers, jarList) {
    const list = Array.isArray(jarList) ? jarList.slice() : [];
    headers.filter(h => h.key.toLowerCase() === 'set-cookie').forEach(h => {
      String(h.value).split(/,(?=\s*[^;,=\s]+=)/).forEach(c => {
        const first = c.split(';')[0]; const i = first.indexOf('=');
        const name = i > 0 ? first.slice(0, i).trim() : '';
        if (name && !list.some(x => x.name === name)) list.push({ name: name, value: first.slice(i + 1).trim() });
      });
    });
    return {
      one(n) { return list.find(x => x.name === n); },
      each(fn) { list.forEach(fn); },
      filter(fn) { return list.filter(fn); },
      find(fn) { return list.find(fn); },
      map(fn) { return list.map(fn); },
      idx(i) { return list[i]; },
      jar() { return makeJar(); },
      get(n) { const c = list.find(x => x.name === n); return c ? c.value : undefined; },
      has(n) { return list.some(x => x.name === n); },
      toObject() { const o = {}; list.forEach(c => { o[c.name] = c.value; }); return o; },
      all() { return list.slice(); },
      count() { return list.length; },
    };
  }
  // pm.cookies.jar(): Postman's callback API, answered at once from the app's cookie jar.
  function makeJar() {
    const N = __native;
    const done = (cb, err, value) => { if (typeof cb === 'function') cb(err ? new Error(err) : null, value); };
    const urlOf = u => (u && typeof u === 'object' && typeof u.toString === 'function') ? u.toString() : String(u);
    return {
      set(url, name, value, cb) {
        let opts = {};
        if (name && typeof name === 'object') { opts = name; cb = value; value = name.value; name = name.name; }
        const err = N.cookieSet(urlOf(url), String(name), value === undefined || value === null ? '' : String(value), JSON.stringify(opts));
        done(cb, err || null, err ? undefined : { name: String(name), value: String(value) });
      },
      get(url, name, cb) {
        const all = JSON.parse(N.cookieAll(urlOf(url)));
        if (all === null) return done(cb, 'Cookie jar is not available here');
        const c = all.find(x => x.name === String(name));
        done(cb, null, c ? c.value : undefined);
      },
      getAll(url, cb) {
        const all = JSON.parse(N.cookieAll(urlOf(url)));
        if (all === null) return done(cb, 'Cookie jar is not available here');
        done(cb, null, all);
      },
      unset(url, name, cb) { const err = N.cookieUnset(urlOf(url), String(name)); done(cb, err || null); },
      clear(url, cb) { const err = N.cookieClear(urlOf(url)); done(cb, err || null); },
    };
  }
  function makeResponse(r) {
    const headers = new HeaderList(r.headers);
    const body = r.body === null || r.body === undefined ? '' : r.body;
    const res = {
      code: r.code, status: r.status, responseTime: r.responseTime, responseSize: r.responseSize,
      headers: headers,
      text() { return body; },
      json() { try { return JSON.parse(body); } catch (e) { throw new Error('JSONError: ' + e.message); } },
      reason() { return r.status; },
      size() { return { body: r.responseSize, header: 0, total: r.responseSize }; },
      toJSON() { return { code: r.code, status: r.status, header: headers.all(), body: body, responseTime: r.responseTime }; },
    };
    res.to = responseAssertion(res, false);
    return res;
  }
  function responseAssertion(res, negate) {
    const t = {};
    const check = (cond, pos, neg) => { if (negate ? cond : !cond) throw new AssertionError(negate ? neg : pos); return t; };
    ['be', 'have', 'and', 'a', 'an', 'is'].forEach(c => Object.defineProperty(t, c, { get() { return t; } }));
    Object.defineProperty(t, 'not', { get() { return responseAssertion(res, !negate); } });
    t.status = function (s) {
      if (typeof s === 'string') return check(res.status === s, "expected response to have status reason '" + s + "' but got '" + res.status + "'", "expected response to not have status reason '" + s + "'");
      return check(res.code === s, 'expected response to have status code ' + s + ' but got ' + res.code, 'expected response to not have status code ' + s);
    };
    t.header = function (name, value) {
      const has = res.headers.has(name);
      if (value === undefined) return check(has, "expected response to have header '" + name + "'", "expected response to not have header '" + name + "'");
      const v = res.headers.get(name);
      return check(v === String(value), "expected response to have header '" + name + "' with value '" + value + "' but got '" + v + "'", "expected response to not have header '" + name + "' with value '" + value + "'");
    };
    t.body = function (exp) {
      const b = res.text();
      if (exp === undefined) return check(b.length > 0, 'expected response to have a body', 'expected response to not have a body');
      if (exp instanceof RegExp) return check(exp.test(b), 'expected response body to match ' + exp, 'expected response body to not match ' + exp);
      if (typeof exp === 'object') { let j; try { j = JSON.parse(b); } catch (e) { j = undefined; } return check(deepEqual(j, exp), 'expected response body to equal ' + fmt(exp), 'expected response body to not equal ' + fmt(exp)); }
      return check(b === String(exp), 'expected response body to equal ' + fmt(exp), 'expected response body to not equal ' + fmt(exp));
    };
    t.jsonBody = function (path, value) {
      let j, ok = true; try { j = JSON.parse(res.text()); } catch (e) { ok = false; }
      if (path === undefined) return check(ok, 'expected response body to be valid JSON', 'expected response body to not be valid JSON');
      if (typeof path === 'object') return check(ok && deepEqual(j, path), 'expected response JSON to equal ' + fmt(path), 'expected response JSON to not equal ' + fmt(path));
      const r = ok ? getPath(j, path) : { found: false };
      if (value === undefined) return check(r.found, "expected response JSON to have path '" + path + "'", "expected response JSON to not have path '" + path + "'");
      return check(r.found && deepEqual(r.value, value), "expected response JSON '" + path + "' to equal " + fmt(value) + ' but got ' + fmt(r.value), "expected response JSON '" + path + "' to not equal " + fmt(value));
    };
    t.responseTime = { below(n) { return check(res.responseTime < n, 'expected response time ' + res.responseTime + 'ms to be below ' + n + 'ms', 'expected response time to not be below ' + n + 'ms'); },
                       above(n) { return check(res.responseTime > n, 'expected response time ' + res.responseTime + 'ms to be above ' + n + 'ms', 'expected response time to not be above ' + n + 'ms'); } };
    const classes = {
      ok: c => c === 200, success: c => c >= 200 && c < 300, info: c => c >= 100 && c < 200, redirection: c => c >= 300 && c < 400,
      clientError: c => c >= 400 && c < 500, serverError: c => c >= 500, error: c => c >= 400, accepted: c => c === 202,
      badRequest: c => c === 400, unauthorized: c => c === 401, forbidden: c => c === 403, notFound: c => c === 404, rateLimited: c => c === 429,
    };
    Object.keys(classes).forEach(k => Object.defineProperty(t, k, { get() { return check(classes[k](res.code), 'expected response to be ' + k + ' but got status ' + res.code, 'expected response to not be ' + k + ' but got status ' + res.code); } }));
    Object.defineProperty(t, 'json', { get() { let ok = true; try { JSON.parse(res.text()); } catch (e) { ok = false; } return check(ok, 'expected response body to be valid JSON', 'expected response body to not be JSON'); } });
    Object.defineProperty(t, 'withBody', { get() { return check(res.text().length > 0, 'expected response to have a body', 'expected response to not have a body'); } });
    return t;
  }

  // ---------- CryptoJS subset (via native CryptoKit) ----------
  function WordArray(hex) { this._hex = hex; this.sigBytes = hex.length / 2; }
  WordArray.prototype.toString = function (enc) { return (enc || CryptoJS.enc.Hex).stringify(this); };
  const CryptoJS = { enc: {
    Hex: { stringify: w => w._hex, parse: s => new WordArray(String(s).toLowerCase()) },
    Base64: { stringify: w => N.hexToBase64(w._hex), parse: s => new WordArray(N.base64ToHex(String(s))) },
    Utf8: { stringify: w => N.hexToUtf8(w._hex), parse: s => new WordArray(N.utf8ToHex(String(s))) },
    Latin1: { stringify: w => N.hexToUtf8(w._hex), parse: s => new WordArray(N.utf8ToHex(String(s))) },
  } };
  const toHex = x => x instanceof WordArray ? x._hex : N.utf8ToHex(str(x));
  ['MD5', 'SHA1', 'SHA256', 'SHA384', 'SHA512'].forEach(a => {
    CryptoJS[a] = m => new WordArray(N.digest(a, toHex(m)));
    CryptoJS['Hmac' + a] = (m, k) => new WordArray(N.hmac(a, toHex(m), toHex(k)));
  });
  CryptoJS.lib = { WordArray: { random: n => new WordArray(N.randomHex(n | 0)) } };

  function uuidv4() { return N.uuid(); }
  const modules = { 'crypto-js': CryptoJS, 'uuid': { v4: uuidv4, v1: () => N.uuidv1() } };
  G.require = function (name) {
    if (modules[name]) return modules[name];
    throw new Error("Module '" + name + "' is not available (available: crypto-js, uuid)");
  };
  G.CryptoJS = CryptoJS;
  G.btoa = s => N.hexToBase64(N.latin1ToHex(String(s)));
  G.atob = s => N.hexToLatin1(N.base64ToHex(String(s)));

  // ---------- xml2Json (Postman's legacy helper; xml2js style: attributes in $, text in _, repeated elements as arrays) ----------
  G.xml2Json = function (xml) {
    const s = String(xml === undefined || xml === null ? '' : xml);
    let i = 0;
    const ent = t => t.replace(/&(lt|gt|amp|quot|apos|#\d+|#x[0-9a-fA-F]+);/g, (m, e) =>
      e === 'lt' ? '<' : e === 'gt' ? '>' : e === 'amp' ? '&' : e === 'quot' ? '"' : e === 'apos' ? "'" :
      e[1] === 'x' ? String.fromCodePoint(parseInt(e.slice(2), 16)) : String.fromCodePoint(parseInt(e.slice(1), 10)));
    const fail = m => { throw new Error('xml2Json: ' + m); };
    const past = (mark, from) => { const e = s.indexOf(mark, from); if (e < 0) fail('"' + mark + '" missing'); return e + mark.length; };
    const nameAt = j => { const m = /^<([^\s\/>!?]+)/.exec(s.slice(j, j + 300)); return m ? m[1] : null; };
    function misc() {
      for (;;) {
        while (i < s.length && /\s/.test(s[i])) i++;
        if (s.startsWith('<?', i)) i = past('?>', i);
        else if (s.startsWith('<!--', i)) i = past('-->', i);
        else if (s.startsWith('<!', i)) i = past('>', i);
        else return;
      }
    }
    function element() {
      const name = nameAt(i);
      if (!name) fail('an element was expected at ' + i);
      i += 1 + name.length;
      const attrs = {}; let hasAttrs = false;
      const re = /\s*([^\s=\/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/y;
      for (;;) {
        re.lastIndex = i; const a = re.exec(s);
        if (!a) break;
        attrs[a[1]] = ent(a[2] !== undefined ? a[2] : a[3]); hasAttrs = true; i = re.lastIndex;
      }
      while (i < s.length && /\s/.test(s[i])) i++;
      if (s.startsWith('/>', i)) { i += 2; return hasAttrs ? { $: attrs } : ''; }
      if (s[i] !== '>') fail('<' + name + '> is broken');
      i++;
      const kids = {}; let hasKids = false; let text = '';
      for (;;) {
        if (i >= s.length) fail('<' + name + '> is not closed');
        if (s.startsWith('</', i)) {
          const e = past('>', i);
          if (s.slice(i + 2, e - 1).trim() !== name) fail('</' + s.slice(i + 2, e - 1).trim() + '> closes <' + name + '>');
          i = e; break;
        }
        if (s.startsWith('<!--', i)) { i = past('-->', i); continue; }
        if (s.startsWith('<![CDATA[', i)) { const e = past(']]>', i); text += s.slice(i + 9, e - 3); i = e; continue; }
        if (s.startsWith('<?', i)) { i = past('?>', i); continue; }
        if (s[i] === '<') {
          const n = nameAt(i); const v = element(); hasKids = true;
          if (!(n in kids)) kids[n] = v;
          else if (Array.isArray(kids[n])) kids[n].push(v);
          else kids[n] = [kids[n], v];
          continue;
        }
        const e = s.indexOf('<', i); const end = e < 0 ? s.length : e;
        text += ent(s.slice(i, end)); i = end;
      }
      text = text.trim();
      if (!hasKids && !hasAttrs) return text;
      const o = {};
      if (hasAttrs) o.$ = attrs;
      if (text) o._ = text;
      return Object.assign(o, kids);
    }
    misc();
    const root = nameAt(i);
    if (!root) fail('no root element');
    const v = element();
    return { [root]: v };
  };

  // ---------- one script execution ----------
  const compiled = {};
  const PARAMS = ['pm', 'console', 'tests', 'postman', 'request', 'responseBody', 'responseCode', 'responseTime', 'responseHeaders', 'environment', 'globals', 'iteration', 'setTimeout', 'clearTimeout'];
  G.__compile = function (kind, src) {
    try { compiled[kind] = new AsyncFunction(PARAMS.join(','), src); return ''; }
    catch (e) { return (e && e.name ? e.name + ': ' : '') + (e && e.message ? e.message : String(e)); }
  };

  let state = null;
  const errText = e => e === undefined || e === null ? String(e) : (e.name && e.message ? e.name + ': ' + e.message : (e.message || String(e)));

  G.__begin = function (kind, inputJSON) {
    const input = JSON.parse(inputJSON);
    const locals = input.locals || {};
    const tests = [];
    const pending = [];
    const timers = [];
    state = { input, locals, tests, timers, skip: false, error: null, legacyTests: {}, req: makeRequest(input.request), timerSeq: 0, vis: undefined };
    const st = state;

    const console = {};
    ['log', 'info', 'warn', 'error', 'debug'].forEach(level => {
      console[level] = function () { N.log(level, Array.prototype.map.call(arguments, a => typeof a === 'string' ? a : fmt(a)).join(' ')); };
    });
    const scope = s => ({
      name: s === 'environment' ? (input.environmentName || 'Environment') : s,
      get(k) { const v = N.varGet(s, String(k)); return v === null ? undefined : v; },
      set(k, v) { N.varSet(s, String(k), str(v)); },
      unset(k) { N.varUnset(s, String(k)); },
      has(k) { return N.varGet(s, String(k)) !== null; },
      clear() { N.varClear(s); },
      toObject() { return JSON.parse(N.varAll(s)); },
      replaceIn(t) { return N.replaceIn(str(t), JSON.stringify(st.locals)); },
    });
    const data = (() => { try { const d = JSON.parse(input.iterationData || '{}'); return d && typeof d === 'object' && !Array.isArray(d) ? d : {}; } catch (e) { return {}; } })();
    const dataText = {};
    Object.keys(data).forEach(k => { const v = data[k]; dataText[k] = v === null || v === undefined ? '' : (typeof v === 'object' ? JSON.stringify(v) : String(v)); });
    // {{variables}} see data under locals: local > data > environment > collection > globals (as in Postman).
    const withData = () => JSON.stringify(Object.assign({}, dataText, st.locals));
    const variables = {
      get(k) { k = String(k); if (Object.prototype.hasOwnProperty.call(st.locals, k)) return st.locals[k]; if (Object.prototype.hasOwnProperty.call(dataText, k)) return dataText[k]; const v = N.lookup(k); return v === null ? undefined : v; },
      set(k, v) { st.locals[String(k)] = str(v); },
      unset(k) { delete st.locals[String(k)]; },
      has(k) { return variables.get(k) !== undefined; },
      clear() { Object.keys(st.locals).forEach(k => delete st.locals[k]); },
      toObject() { return Object.assign(JSON.parse(N.varAll('globals')), JSON.parse(N.varAll('collection')), JSON.parse(N.varAll('environment')), dataText, st.locals); },
      replaceIn(t) { return N.replaceIn(str(t), withData()); },
    };
    const iterationData = {
      get(k) { k = String(k); return Object.prototype.hasOwnProperty.call(data, k) ? data[k] : undefined; },
      has(k) { return Object.prototype.hasOwnProperty.call(data, String(k)); },
      toObject() { return JSON.parse(JSON.stringify(data)); },
      toJSON() { return JSON.parse(JSON.stringify(data)); },
      unset(k) { delete data[String(k)]; delete dataText[String(k)]; },
      set() {},
      replaceIn(t) { return N.replaceIn(str(t), withData()); },
    };
    function test(name, fn) {
      const record = (passed, error) => tests.push({ name: String(name), passed: passed, error: error === undefined ? null : error, skipped: false });
      try {
        const r = fn && fn();
        if (r && typeof r.then === 'function') pending.push(r.then(() => record(true), e => record(false, errText(e))));
        else record(true);
      } catch (e) { record(false, errText(e)); }
      return pm;
    }
    test.skip = name => { tests.push({ name: String(name), passed: true, error: null, skipped: true }); return pm; };

    const response = input.response ? makeResponse(input.response) : undefined;
    const pm = {
      info: { eventName: kind, iteration: input.iteration, iterationCount: input.iterationCount, requestName: input.requestName || 'Request', requestId: input.requestId },
      environment: scope('environment'), collectionVariables: scope('collection'), globals: scope('globals'), variables: variables,
      iterationData: iterationData,
      request: st.req,
      response: response,
      cookies: parseCookies(response ? response.headers.all() : [], (() => { try { return JSON.parse(N.cookieAll(N.replaceIn(st.req.url.toString(), withData()))); } catch (e) { return null; } })()),
      test: test,
      expect: expect,
      execution: { skipRequest() { st.skip = true; }, setNextRequest() {}, location: input.location || [] },
      setNextRequest() {},
      sendRequest(spec, cb) {
        const out = JSON.parse(N.sendRequest(JSON.stringify(normalizeSend(spec)), withData()));
        const err = out.error ? new Error(out.error) : null;
        const res = err ? null : makeResponse(out);
        if (typeof cb === 'function') { try { cb(err, res); } catch (e) { st.error = st.error || errText(e); } return undefined; }
        return err ? Promise.reject(err) : Promise.resolve(res);
      },
      visualizer: {
        set(template, data, options) {
          let json = 'null';
          try { json = data === undefined ? 'null' : JSON.stringify(data); } catch (e) { throw new Error('pm.visualizer.set: data could not be turned into JSON (' + errText(e) + ')'); }
          st.vis = { template: str(template), data: json === undefined ? 'null' : json };
        },
        clear() { st.vis = null; },
      },
      require: G.require,
    };
    const legacyTests = st.legacyTests;
    const postman = {
      setEnvironmentVariable: (k, v) => pm.environment.set(k, v), getEnvironmentVariable: k => pm.environment.get(k),
      clearEnvironmentVariable: k => pm.environment.unset(k), clearEnvironmentVariables: () => pm.environment.clear(),
      setGlobalVariable: (k, v) => pm.globals.set(k, v), getGlobalVariable: k => pm.globals.get(k),
      clearGlobalVariable: k => pm.globals.unset(k), clearGlobalVariables: () => pm.globals.clear(),
      getResponseHeader: n => response ? response.headers.get(n) : undefined,
      setNextRequest() {},
    };
    const legacyRequest = { url: st.req.url.toString(), method: st.req.method, headers: st.req.headers.toObject(), data: st.req.body.raw };
    const setTimeout = (fn, ms) => { const id = ++st.timerSeq; timers.push({ id, fn, at: (ms | 0) * 1000 + id }); return id; };
    const clearTimeout = id => { const i = timers.findIndex(t => t.id === id); if (i >= 0) timers.splice(i, 1); };
    const args = [pm, console, legacyTests, postman, legacyRequest,
      response ? response.text() : undefined,
      response ? { code: response.code, name: response.status, detail: response.status } : undefined,
      response ? response.responseTime : undefined,
      response ? response.headers.toObject() : undefined,
      pm.environment.toObject(), pm.globals.toObject(), input.iteration, setTimeout, clearTimeout];
    st.pending = pending;
    const fn = compiled[kind];
    if (!fn) return;
    fn.apply(undefined, args).catch(e => { st.error = st.error || errText(e); });
  };

  function normalizeSend(spec) {
    if (typeof spec === 'string') return { url: spec, method: 'GET', headers: [], body: null };
    const url = typeof spec.url === 'object' && spec.url !== null ? String(spec.url.raw !== undefined ? spec.url.raw : spec.url) : String(spec.url);
    let headers = [];
    const h = spec.header || spec.headers;
    if (Array.isArray(h)) headers = h.map(x => parseHeader(x));
    else if (h instanceof HeaderList) headers = h.all();
    else if (typeof h === 'string') headers = h.split('\n').filter(x => x.trim()).map(x => parseHeader(x));
    else if (h && typeof h === 'object') headers = Object.keys(h).map(k => ({ key: k, value: str(h[k]) }));
    let body = null;
    const b = spec.body;
    const hasType = () => headers.some(x => x.key.toLowerCase() === 'content-type');
    if (typeof b === 'string') body = b;
    else if (b && b.mode === 'raw') { body = str(b.raw); if (!hasType() && /^\s*[\[{]/.test(body)) headers.push({ key: 'Content-Type', value: 'application/json' }); }
    else if (b && (b.mode === 'urlencoded' || b.mode === 'formdata')) {
      const list = [].concat(b[b.mode] || []);
      body = list.filter(p => !p.disabled).map(p => encodeURIComponent(p.key) + '=' + encodeURIComponent(str(p.value))).join('&');
      if (!hasType()) headers.push({ key: 'Content-Type', value: 'application/x-www-form-urlencoded' });
    }
    else if (b && b.mode === 'graphql') { body = JSON.stringify(b.graphql || {}); if (!hasType()) headers.push({ key: 'Content-Type', value: 'application/json' }); }
    return { url, method: String(spec.method || 'GET').toUpperCase(), headers: headers.map(x => ({ name: x.key, value: x.value })), body };
  }

  G.__runTimer = function () {
    const st = state; if (!st || !st.timers.length) return false;
    st.timers.sort((a, b) => a.at - b.at);
    const t = st.timers.shift();
    try { const r = t.fn(); if (r && typeof r.catch === 'function') r.catch(e => { st.error = st.error || errText(e); }); }
    catch (e) { st.error = st.error || errText(e); }
    return true;
  };

  G.__end = function () {
    const st = state;
    Object.keys(st.legacyTests).forEach(k => st.tests.push({ name: k, passed: !!st.legacyTests[k], error: st.legacyTests[k] ? null : 'tests["' + k + '"] is false', skipped: false }));
    const locals = {}; Object.keys(st.locals).forEach(k => { locals[k] = str(st.locals[k]); });
    // vis: undefined = not touched, null = pm.visualizer.clear(), object = set
    let visualizer = null;
    if (st.vis && typeof G.__visualize === 'function') {
      const r = JSON.parse(G.__visualize(st.vis.template, st.vis.data));
      visualizer = { template: st.vis.template, data: st.vis.data, html: r.html || '', error: r.error || null };
    }
    const out = { request: nativeRequest(st.req), locals, skip: st.skip, error: st.error, tests: st.tests,
      visualizer, visualizerCleared: st.vis === null };
    state = null;
    return JSON.stringify(out);
  };
})(this);
"""##
