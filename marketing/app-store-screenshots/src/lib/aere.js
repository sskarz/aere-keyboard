/* Aere App Store screenshots: layout + a hand-drawn "pen" (the same seeded maths as website/site.js and the app's
   ScribblePen), so every line wobbles the same way on every render.

   A shot page calls
     Aere.shot({ portrait: LAYOUT, landscape: LAYOUT })
   and the orientation is picked from the window: portrait pages are 1320 design px wide (iPhone 6.9" and 6.3"),
   landscape pages are 2007 design px tall (iPhone Duo, unfolded). LAYOUT is
     { device: { kind: 'iphone'|'duo', src, x, y, w },            w = width of the screen (glass) in design px
       cards:  [ { type: 'zoom', src, crop: [x, y, w, h], x, y, w, rot, r },     crop in the capture's own pixels
                 { type: 'note', html, x, y, w, h, rot, pad } ],
       marks:  [ { type: 'arrow'|'line'|'loop'|'cross'|'cursor', ... } ],
       free:   [ { html, x, y, w } ] }                              loose handwriting on the paper
   Points in marks may be [x, y] on the page or ['s', fx, fy]: a fraction of the device's screen.
   When everything is drawn, window.__ready = true (render.cjs waits for it). */
(function () {
  'use strict';
  var NS = 'http://www.w3.org/2000/svg';

  /* ---------------- Pen (from website/site.js) ---------------- */
  function hash(n, s) {
    var x = Math.imul(n ^ 0x9e3779b9, 0x85ebca6b) ^ Math.imul((s + 0x632be5ab) | 0, 0xc2b2ae35);
    x ^= x >>> 15; x = Math.imul(x, 0x2c1b3c6d);
    x ^= x >>> 12; x = Math.imul(x, 0x297a2d39);
    x ^= x >>> 15;
    return (x >>> 0) / 4294967295 * 2 - 1;
  }
  function noise(x, s) {
    var i = Math.floor(x), f = x - i, u = f * f * (3 - 2 * f);
    return hash(i, s) * (1 - u) + hash(i + 1, s) * u;
  }
  function r1(n) { return Math.round(n * 10) / 10; }
  function poly(p) {
    var d = 'M' + r1(p[0][0]) + ' ' + r1(p[0][1]);
    for (var i = 1; i < p.length; i++) d += 'L' + r1(p[i][0]) + ' ' + r1(p[i][1]);
    return d;
  }
  function curve(p) {
    if (p.length < 3) return poly(p);
    var d = 'M' + r1(p[0][0]) + ' ' + r1(p[0][1]);
    for (var i = 0; i < p.length - 1; i++) {
      var p0 = p[i - 1] || p[i], a = p[i], b = p[i + 1], p3 = p[i + 2] || b;
      d += 'C' + r1(a[0] + (b[0] - p0[0]) / 6) + ' ' + r1(a[1] + (b[1] - p0[1]) / 6) + ' ' +
        r1(b[0] - (p3[0] - a[0]) / 6) + ' ' + r1(b[1] - (p3[1] - a[1]) / 6) + ' ' + r1(b[0]) + ' ' + r1(b[1]);
    }
    return d;
  }
  function along(pts, step) {
    var out = [], s = 0;
    for (var i = 0; i < pts.length - 1; i++) {
      var a = pts[i], b = pts[i + 1], L = Math.hypot(b[0] - a[0], b[1] - a[1]);
      if (L < 1e-6) continue;
      var n = Math.max(1, Math.ceil(L / step));
      for (var k = 0; k < n; k++) { var u = k / n; out.push([a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u, s + L * u]); }
      s += L;
    }
    var z = pts[pts.length - 1];
    out.push([z[0], z[1], s]);
    return out;
  }
  function wob(dense, seed, amp, wl) {
    return dense.map(function (p, i) {
      var a = dense[Math.max(0, i - 1)], b = dense[Math.min(dense.length - 1, i + 1)];
      var nx = a[1] - b[1], ny = b[0] - a[0], l = Math.hypot(nx, ny) || 1;
      var o = amp * (noise(p[2] / wl, seed) * 0.78 + noise(p[2] / wl * 2.7 + 17.3, seed + 101) * 0.22);
      return [p[0] + nx / l * o, p[1] + ny / l * o];
    });
  }
  /* Our pages are ~4x the website's drawings, so the wobble's wavelength and step scale up with K. */
  var K = 3.2;
  function rough(pts, seed, amp, step) { return curve(wob(along(pts, (step || 9) * K), seed, (amp == null ? 0.9 : amp) * K, 46 * K)); }

  var pen = {
    line: function (x1, y1, x2, y2, seed, amp, bow) {
      var pts = [], n = 8;
      for (var i = 0; i <= n; i++) {
        var u = i / n, b = (bow || 0) * Math.sin(u * Math.PI);
        var nx = -(y2 - y1), ny = x2 - x1, l = Math.hypot(nx, ny) || 1;
        pts.push([x1 + (x2 - x1) * u + nx / l * b, y1 + (y2 - y1) * u + ny / l * b]);
      }
      return rough(pts, seed, amp == null ? 0.7 : amp);
    },
    /* Rounded rectangle in one stroke that overshoots its start, like a marker. */
    box: function (x, y, w, h, r, seed, amp) {
      r = Math.min(r, w / 2, h / 2);
      var p = [[x + r + 9, y + 1.8], [x + w - r, y]];
      function arc(cx, cy, a0) { for (var k = 1; k <= 6; k++) { var a = a0 + k / 6 * Math.PI / 2; p.push([cx + r * Math.cos(a), cy + r * Math.sin(a)]); } }
      arc(x + w - r, y + r, -Math.PI / 2); p.push([x + w, y + h - r]);
      arc(x + w - r, y + h - r, 0); p.push([x + r, y + h]);
      arc(x + r, y + h - r, Math.PI / 2); p.push([x, y + r]);
      arc(x + r, y + r, Math.PI); p.push([x + r + Math.min(48, w * 0.3), y - 4.5]);
      return rough(p, seed, amp == null ? 0.9 : amp);
    },
    rect: function (x, y, w, h, r) {
      r = Math.min(r, w / 2, h / 2);
      return 'M' + (x + r) + ' ' + y + 'H' + (x + w - r) + 'A' + r + ' ' + r + ' 0 0 1 ' + (x + w) + ' ' + (y + r) +
        'V' + (y + h - r) + 'A' + r + ' ' + r + ' 0 0 1 ' + (x + w - r) + ' ' + (y + h) + 'H' + (x + r) +
        'A' + r + ' ' + r + ' 0 0 1 ' + x + ' ' + (y + h - r) + 'V' + (y + r) + 'A' + r + ' ' + r + ' 0 0 1 ' + (x + r) + ' ' + y + 'Z';
    },
    loop: function (cx, cy, rx, ry, seed, turns, start) {
      turns = turns || 1.14; start = start == null ? -2.3 : start;
      var p = [], end = start + turns * Math.PI * 2, tilt = -0.05;
      for (var t = start; t <= end; t += 0.05) {
        var k = 1 + 0.05 * noise(t * 0.9, seed) - 0.05 * (t - start) / (Math.PI * 2);
        var ex = rx * k * Math.cos(t), ey = ry * k * Math.sin(t);
        p.push([cx + ex * Math.cos(tilt) - ey * Math.sin(tilt), cy + ex * Math.sin(tilt) + ey * Math.cos(tilt)]);
      }
      return curve(p);
    },
    zig: function (x, y, w, h, n, seed) {
      var p = [];
      for (var i = 0; i <= n; i++) {
        var j = hash(i, seed);
        p.push([x + w * i / n + j * w / n * 0.25, (i % 2 ? y + h : y) + j * h * 0.12]);
      }
      return poly(p);
    },
    curve: function (pts, seed, amp) { return rough(pts, seed || 1, amp == null ? 0.5 : amp, 7); },
    head: function (x, y, ang, len) {
      var a1 = ang + Math.PI * 0.8, a2 = ang - Math.PI * 0.8;
      return 'M' + r1(x + len * Math.cos(a1)) + ' ' + r1(y + len * Math.sin(a1)) + 'L' + r1(x) + ' ' + r1(y) +
        'L' + r1(x + len * Math.cos(a2)) + ' ' + r1(y + len * Math.sin(a2));
    },
    cloud: function (cx, cy, rx, ry, seed) {
      var p = [], bumps = 6;
      for (var t = -Math.PI; t <= Math.PI + 0.4; t += 0.04) {
        var bottom = Math.sin(t) > 0.35;
        var k = 1 + (bottom ? 0.03 : 0.2 * Math.abs(Math.sin(t * bumps / 2))) + 0.03 * noise(t * 2, seed);
        p.push([cx + rx * k * Math.cos(t), cy + ry * k * Math.sin(t) * (bottom ? 0.8 : 1)]);
      }
      return curve(p);
    },
    /* Logo-style untangle: three shrinking loops pulled into a straight line (brand/README.md, "Untangle"). */
    untangle: function (x0, y0, len, h, seed) {
      var p = [], T = 5 * Math.PI, lead = len * 0.62;
      for (var t = 0; t <= T; t += 0.05) {
        var s = t / T, d = h * Math.pow(1 - s, 0.55);
        p.push([x0 + lead * s - d * Math.sin(t) * 0.42, y0 - d * Math.cos(t) + d * 0 + 0.02 * h * noise(t, seed)]);
      }
      p.push([x0 + len, y0 - (h * Math.pow(0, 0.55))]);
      return curve(p);
    }
  };

  /* ---------------- DOM helpers ---------------- */
  function el(tag, attrs, parent) {
    var e = document.createElementNS(NS, tag);
    for (var k in attrs) if (attrs[k] != null) e.setAttribute(k, attrs[k]);
    if (parent) parent.appendChild(e);
    return e;
  }
  function svgBox(parent, x, y, w, h) {
    var s = el('svg', { width: w, height: h, viewBox: x + ' ' + y + ' ' + w + ' ' + h }, parent);
    s.style.left = x + 'px'; s.style.top = y + 'px';
    return s;
  }
  var defsDone = {};
  function checker(svg, cell) {
    var id = 'chk' + cell;
    var defs = el('defs', {}, svg);
    var p = el('pattern', { id: id, width: cell * 2, height: cell * 2, patternUnits: 'userSpaceOnUse' }, defs);
    el('rect', { x: 0, y: 0, width: cell, height: cell, 'class': 'fill-ink' }, p);
    el('rect', { x: cell, y: cell, width: cell, height: cell, 'class': 'fill-ink' }, p);
    return 'url(#' + id + ')';
  }
  function stroke(svg, d, w, cls) {
    var p = el('path', { d: d, 'class': 'ink ' + (cls || '') }, svg);
    p.style.strokeWidth = w;
    return p;
  }

  /* A paper sheet: checker shadow down-right, card face, hand-drawn ink outline. Drawn into `host` (0,0,w,h). */
  function sheet(host, w, h, o) {
    o = o || {};
    var r = o.r == null ? 44 : o.r, off = o.off == null ? 16 : o.off, sw = o.sw || 5.5, pad = 40;
    var s = svgBox(host, -pad, -pad, w + pad * 2 + off, h + pad * 2 + off);
    s.style.zIndex = o.z == null ? 0 : o.z;
    if (off) el('path', { d: pen.rect(off, off, w, h, r), fill: checker(s, o.cell || 4) }, s);
    if (o.fill !== false) el('path', { d: pen.rect(0, 0, w, h, r), 'class': 'fill-card' }, s);
    stroke(s, pen.box(0, 0, w, h, r, o.seed || 3, o.amp == null ? 0.9 : o.amp), sw, o.cls);
    return s;
  }

  /* ---------------- Layout ---------------- */
  var stage, marksSvg, screen = null, scale = 1;

  function P(p) {
    if (p[0] === 's') return [screen.x + screen.w * p[1], screen.y + screen.h * p[2]];
    return p;
  }

  function loadImage(src) {
    return new Promise(function (res, rej) {
      var i = new Image();
      i.onload = function () { res(i); };
      i.onerror = function () { rej(new Error('missing ' + src)); };
      i.src = src;
    });
  }

  function device(d, img) {
    var duo = d.kind === 'duo', fold = d.kind === 'fold';
    var w = d.w, h = Math.round(w * img.naturalHeight / img.naturalWidth);
    var bez = Math.round(w * (duo ? 0.017 : 0.03));
    var rGlass = duo ? w * 0.026 : fold ? w * 0.09 : w * 0.142, r = rGlass + bez;
    var W = w + bez * 2, H = h + bez * 2;
    var box = document.createElement('div');
    box.className = 'device ' + d.kind;
    box.style.left = d.x + 'px'; box.style.top = d.y + 'px';
    box.style.width = W + 'px'; box.style.height = H + 'px';
    stage.appendChild(box);
    var s = sheet(box, W, H, { r: r, off: 22, sw: 7, seed: 11, cell: 5, amp: 0.8 });
    // side buttons, short ink strokes
    if (fold) {
      // the closed Duo: the fold is the left edge, drawn as a second line along the spine; buttons on the right
      stroke(s, pen.line(-13, H * 0.1, -13, H * 0.9, 41, 0.3), 5);
      [[0.2, 0.09], [0.33, 0.13]].forEach(function (b, i) {
        stroke(s, pen.line(W + 9, H * b[0], W + 9, H * (b[0] + b[1]), 22 + i, 0.3), 10);
      });
    } else if (!duo) {
      [[-1, 0.19, 0.045], [-1, 0.27, 0.075], [-1, 0.37, 0.075], [1, 0.29, 0.11]].forEach(function (b, i) {
        var x = b[0] < 0 ? -9 : W + 9;
        stroke(s, pen.line(x, H * b[1], x, H * (b[1] + b[2]), 20 + i, 0.3), 10);
      });
    } else {
      // the hinge: a faint crease across the middle, top and bottom edges
      stroke(s, pen.line(W / 2, -14, W / 2, 6, 31, 0.2), 6, 'faint');
      stroke(s, pen.line(W / 2, H - 6, W / 2, H + 14, 33, 0.2), 6, 'faint');
      [[-1, 0.18, 0.1], [-1, 0.32, 0.1]].forEach(function (b, i) {
        stroke(s, pen.line(W * b[1], -9, W * (b[1] + b[2]), -9, 24 + i, 0.3), 10);
      });
    }
    var glass = document.createElement('div');
    glass.className = 'glass';
    glass.style.left = bez + 'px'; glass.style.top = bez + 'px';
    glass.style.width = w + 'px'; glass.style.height = h + 'px';
    glass.style.borderRadius = rGlass + 'px';
    img.alt = '';
    glass.appendChild(img);
    box.appendChild(glass);
    // thin inner line around the glass
    var s2 = svgBox(box, -20, -20, W + 40, H + 40);
    stroke(s2, pen.box(bez, bez, w, h, rGlass, 5, 0.35), 2.4);
    screen = { x: d.x + bez, y: d.y + bez, w: w, h: h, img: img };
  }

  function card(c, img) {
    var box = document.createElement('div');
    box.className = 'card ' + c.type;
    var w = c.w, h;
    var face = document.createElement('div');
    face.className = 'face';
    if (c.type === 'zoom') {
      var cr = c.crop, k = w / cr[2];
      h = Math.round(cr[3] * k);
      face.style.backgroundImage = 'url("' + c.src + '")';
      face.style.backgroundSize = (img.naturalWidth * k) + 'px ' + (img.naturalHeight * k) + 'px';
      face.style.backgroundPosition = (-cr[0] * k) + 'px ' + (-cr[1] * k) + 'px';
      face.style.borderRadius = (c.r == null ? 40 : c.r) + 'px';
      face.style.backgroundColor = c.bg || '#fff';
    } else {
      h = c.h;
      face.innerHTML = '<div class="note-body" style="padding:' + (c.pad || '40px 56px') + '">' + c.html + '</div>';
      if (c.style) face.setAttribute('style', c.style);
    }
    var at = c.at ? P(c.at) : [c.x, c.y];
    if (c.center) { at = [at[0] - w / 2, at[1] - h / 2]; }
    c.box = { x: at[0], y: at[1], w: w, h: h };
    box.style.left = at[0] + 'px'; box.style.top = at[1] + 'px';
    box.style.width = w + 'px'; box.style.height = h + 'px';
    if (c.rot) box.style.transform = 'rotate(' + c.rot + 'deg)';
    stage.appendChild(box);
    sheet(box, w, h, { r: c.r == null ? 40 : c.r, off: c.off == null ? 16 : c.off, sw: 5.5, seed: c.seed || 7 });
    box.appendChild(face);
    if (c.type === 'zoom') { // the outline again, over the picture
      var s = svgBox(box, -30, -30, w + 60, h + 60);
      stroke(s, pen.box(0, 0, w, h, c.r == null ? 40 : c.r, c.seed || 7, 0.9), 5.5);
    }
    return box;
  }

  function mark(m) {
    var s = marksSvg, w = m.w || 7, cls = m.red ? 'red' : (m.faint ? 'faint' : '');
    if (m.type === 'arrow' || m.type === 'line') {
      var pts = m.pts.map(P);
      stroke(s, pen.curve(pts, m.seed || 4, m.amp == null ? 0.4 : m.amp), w, cls);
      if (m.type === 'arrow') {
        var a = pts[pts.length - 2], b = pts[pts.length - 1];
        stroke(s, pen.head(b[0], b[1], Math.atan2(b[1] - a[1], b[0] - a[0]), m.head || 38), w, cls);
      }
    } else if (m.type === 'loop') {
      var c = P(m.c);
      stroke(s, pen.loop(c[0], c[1], m.rx, m.ry, m.seed || 7, m.turns, m.start), w, cls || 'red');
    } else if (m.type === 'cross') { // a red X, e.g. over the cloud
      var c2 = P(m.c), q = m.size;
      stroke(s, pen.line(c2[0] - q, c2[1] - q * 0.85, c2[0] + q, c2[1] + q * 0.85, 12, 0.6), w, 'red');
      stroke(s, pen.line(c2[0] + q, c2[1] - q * 0.85, c2[0] - q, c2[1] + q * 0.85, 13, 0.6), w, 'red');
    } else if (m.type === 'cloud') {
      var c3 = P(m.c);
      stroke(s, pen.cloud(c3[0], c3[1], m.rx, m.ry, m.seed || 5), w, cls);
    } else if (m.type === 'cursor') { // the red text cursor
      var c4 = P(m.c);
      el('path', { d: pen.rect(c4[0], c4[1], m.bw || 16, m.bh || 90, 3), 'class': 'fill-red' }, s);
    } else if (m.type === 'box') { // a hand-drawn rounded box (e.g. a phone sketch), optionally on a card face
      var b0 = P(m.at);
      if (m.fill) {
        if (m.shadow) el('path', { d: pen.rect(b0[0] + m.shadow, b0[1] + m.shadow, m.bw, m.bh, m.r || 30), fill: checker(s, 4) }, s);
        el('path', { d: pen.rect(b0[0], b0[1], m.bw, m.bh, m.r || 30), 'class': 'fill-card' }, s);
      }
      stroke(s, pen.box(b0[0], b0[1], m.bw, m.bh, m.r || 30, m.seed || 5, m.amp == null ? 0.8 : m.amp), w, cls);
    } else if (m.type === 'dots') { // a dotted trail
      var a0 = P(m.from), a1 = P(m.to), n = m.n || 6;
      for (var i = 0; i < n; i++) {
        var u = i / (n - 1), x = a0[0] + (a1[0] - a0[0]) * u, y = a0[1] + (a1[1] - a0[1]) * u - Math.sin(u * Math.PI) * (m.bow || 0);
        el('circle', { cx: x, cy: y, r: m.dr || 9, 'class': 'fill-ink' }, s);
      }
    } else if (m.type === 'path') {
      stroke(s, m.d, w, cls);
    }
  }

  /* Red marks inside text: .zig (scribbled out), .ul (underlined), .ring (circled); headline .mk (marker). */
  function textMarks() {
    var sr = stage.getBoundingClientRect(), z = scale;
    function rect(e) {
      var r = e.getBoundingClientRect();
      // getBoundingClientRect is in screen px (the stage is scaled); bring it back to design px
      return { x: (r.left - sr.left) / z, y: (r.top - sr.top) / z, w: r.width / z, h: r.height / z };
    }
    Array.prototype.forEach.call(document.querySelectorAll('.zig'), function (e, i) {
      var r = rect(e), n = Math.max(4, Math.round(r.w / (r.h * 0.26)));
      stroke(marksSvg, pen.zig(r.x - 4, r.y + r.h * 0.47, r.w + 8, r.h * 0.3, n, 9 + i), r.h * 0.06, 'red');
    });
    Array.prototype.forEach.call(document.querySelectorAll('.ul'), function (e, i) {
      var r = rect(e);
      stroke(marksSvg, pen.curve([[r.x, r.y + r.h * 0.97], [r.x + r.w * 0.5, r.y + r.h * 1.0], [r.x + r.w, r.y + r.h * 0.95]], 30 + i, 0.25), r.h * 0.075, 'red');
    });
    Array.prototype.forEach.call(document.querySelectorAll('.ring'), function (e, i) {
      var r = rect(e);
      stroke(marksSvg, pen.loop(r.x + r.w / 2, r.y + r.h * 0.55, r.w / 2 + 16, r.h / 2 + 2, 40 + i), r.h * 0.055, 'red');
    });
    Array.prototype.forEach.call(document.querySelectorAll('.mk'), function (e, i) {
      var r = rect(e), y = r.y + r.h * 0.97;
      var d = pen.curve([[r.x + 6, y + 4], [r.x + r.w * 0.35, y - 6], [r.x + r.w * 0.7, y + 2], [r.x + r.w - 4, y - 8]], 50 + i, 0.3);
      stroke(marksSvg, d, r.h * 0.085, 'red');
    });
  }

  function setup() {
    var W = window.innerWidth, H = window.innerHeight, land = W > H;
    // Three page shapes: tall iPhone portrait, the closed iPhone Duo (outer display, 1398 x 2034, ~0.69), and the
    // unfolded Duo (inner display, landscape).
    var mode = land ? 'landscape' : (W / H > 0.6 ? 'closed' : 'portrait');
    var z = land ? H / 2007 : mode === 'closed' ? W / 1398 : W / 1320;
    var root = document.documentElement;
    root.classList.add(mode);
    stage = document.querySelector('.stage');
    scale = z;
    stage.style.transformOrigin = '0 0';
    stage.style.transform = 'scale(' + z + ')';
    var dw = Math.round(W / z), dh = Math.round(H / z);
    stage.style.width = dw + 'px'; stage.style.height = dh + 'px';
    marksSvg = el('svg', { 'class': 'marks', width: dw, height: dh, viewBox: '0 0 ' + dw + ' ' + dh }, stage);
    return { land: land, mode: mode, w: dw, h: dh };
  }

  /* The standard device placement: a big iPhone under the words, or the unfolded Duo to the right of them. */
  function place(env, kind) {
    if (env.mode === 'closed') { // the closed Duo: a wide phone under the words
      var cw = 900, cbez = Math.round(cw * 0.03), ch = cw * 2034 / 1398;
      return { kind: kind || 'fold', w: cw, x: Math.round((env.w - cw) / 2 - cbez), y: Math.round(env.h - (ch + cbez * 2) - 52) };
    }
    if (!env.land) {
      var w = 1000, bez = 30, h = 1000 * 2868 / 1320, H = h + bez * 2;
      return { kind: kind || 'iphone', w: w, x: 130, y: Math.round(env.h - 46 - H) };
    }
    var dw = 1900, dbez = Math.round(dw * 0.017), dh = dw * 2006 / 2852;
    return { kind: kind || 'duo', w: dw, x: Math.round((env.w - dw) / 2 - dbez), y: Math.round(env.h - (dh + dbez * 2) - 76) };
  }

  window.Aere = {
    pen: pen,
    place: place,
    shot: function (layouts) {
      var go = function () {
        var env = setup();
        var L = layouts[env.mode] || layouts[env.land ? 'landscape' : 'portrait'];
        if (typeof L === 'function') L = L(env);
        var srcs = [];
        if (L.device) srcs.push(L.device.src);
        (L.cards || []).forEach(function (c) { if (c.type === 'zoom') srcs.push(c.src); });
        Promise.all([document.fonts.ready].concat(srcs.map(loadImage))).then(function (res) {
          var imgs = res.slice(1), i = 0;
          if (L.device) device(L.device, imgs[i++]);
          (L.cards || []).forEach(function (c) { card(c, c.type === 'zoom' ? imgs[i++] : null); });
          (L.free || []).forEach(function (f) {
            var d = document.createElement('div');
            d.className = 'free';
            var fa = f.at ? P(f.at) : [f.x, f.y];
            d.style.left = fa[0] + 'px'; d.style.top = fa[1] + 'px';
            if (f.w) d.style.width = f.w + 'px';
            if (f.rot) d.style.transform = 'rotate(' + f.rot + 'deg)';
            d.innerHTML = f.html;
            stage.appendChild(d);
          });
          (L.marks || []).forEach(mark);
          return document.fonts.ready;
        }).then(function () {
          textMarks();
          window.__ready = true;
        }).catch(function (e) { window.__error = String(e); window.__ready = true; });
      };
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', go); else go();
    }
  };
})();
