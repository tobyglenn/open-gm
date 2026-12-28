/** Small SVG charts: one measure, one hue, a tooltip on every mark. Colors come from the CSS variables in charts.css. */
const Charts = (() => {
    const NS = 'http://www.w3.org/2000/svg';
    const el = (name, attrs = {}, parent) => {
        const n = document.createElementNS(NS, name);
        Object.entries(attrs).forEach(([k, v]) => n.setAttribute(k, v));
        if (parent) parent.appendChild(n);
        return n;
    };
    const short = n => n >= 10000 ? (n / 1000).toFixed(n >= 100000 ? 0 : 1).replace(/\.0$/, '') + 'k' : (Math.round(n * 10) / 10).toLocaleString();
    const niceDate = d => { const [y, m, n] = d.split('-').map(Number); return new Date(y, m - 1, n).toLocaleDateString(undefined, { month: 'short', day: 'numeric' }); };

    let tip;
    function showTip(ev, html) {
        if (!tip) { tip = document.createElement('div'); tip.className = 'chart-tip'; tip.setAttribute('role', 'status'); document.body.appendChild(tip); }
        tip.innerHTML = html;
        tip.style.display = 'block';
        const box = ev.target.getBoundingClientRect(), x = ev.clientX || box.left + box.width / 2, y = ev.clientY || box.top;
        tip.style.left = Math.max(8, Math.min(innerWidth - tip.offsetWidth - 8, x + 14)) + 'px';
        tip.style.top = Math.max(8, y - tip.offsetHeight - 12) + 'px';
    }
    const hideTip = () => { if (tip) tip.style.display = 'none'; };
    function hover(node, html) {
        node.setAttribute('tabindex', '0');
        node.setAttribute('aria-label', html.replace(/<br>/g, ', ').replace(/<[^>]+>/g, ''));
        ['mousemove', 'focus'].forEach(e => node.addEventListener(e, ev => showTip(ev, html)));
        ['mouseleave', 'blur'].forEach(e => node.addEventListener(e, hideTip));
    }

    /** Round numbers for the axis, at most five of them. */
    function ticks(lo, hi) {
        const raw = (hi - lo || 1) / 4, mag = 10 ** Math.floor(Math.log10(raw)), step = [1, 2, 2.5, 5, 10].map(k => k * mag).find(k => k >= raw);
        const from = Math.floor(lo / step) * step, out = [];
        for (let v = from; ; v += step) { out.push(+v.toFixed(6)); if (v >= hi) break; }
        return out;
    }

    function frame(host, height, lo, hi) {
        host.innerHTML = '';
        const W = Math.max(280, host.clientWidth), pad = { l: 44, r: 12, t: 16, b: 24 }, t = ticks(lo, hi);
        const svg = el('svg', { width: W, height, class: 'responsive-chart', viewBox: `0 0 ${W} ${height}`, role: 'group' }, host);
        const y = v => height - pad.b - (v - t[0]) / (t[t.length - 1] - t[0] || 1) * (height - pad.t - pad.b);
        t.forEach(v => {
            el('line', { x1: pad.l, x2: W - pad.r, y1: y(v), y2: y(v), class: 'grid' }, svg);
            el('text', { x: pad.l - 8, y: y(v) + 4, class: 'tick', 'text-anchor': 'end' }, svg).textContent = short(v);
        });
        return { svg, W, H: height, pad, y };
    }

    const empty = (host, text) => { host.innerHTML = `<p class="text-sm text-gray-500 py-8 text-center">${esc(text)}</p>`; };

    /** rows: [{label, value, tip}] */
    function bars(host, rows, { height = 200, none = 'Nothing to show yet.' } = {}) {
        if (!rows.some(r => r.value)) return empty(host, none);
        const { svg, W, H, pad, y } = frame(host, height, 0, Math.max(...rows.map(r => r.value)));
        const slot = (W - pad.l - pad.r) / rows.length, w = Math.min(24, Math.max(3, slot - 2));
        const every = Math.ceil(rows.length / Math.max(1, Math.floor((W - pad.l) / 64)));
        const top = rows.reduce((a, r) => r.value > a.value ? r : a), last = rows[rows.length - 1];
        rows.forEach((r, i) => {
            const x = pad.l + slot * i + (slot - w) / 2, h = H - pad.b - y(r.value), c = Math.min(4, w / 2, h);
            if (h > 0) el('path', { d: `M${x},${H - pad.b}v${-(h - c)}q0,${-c} ${c},${-c}h${w - 2 * c}q${c},0 ${c},${c}v${h - c}z`, class: 'bar' }, svg);
            if (r === top || (r === last && r.value && i - rows.indexOf(top) > 1)) el('text', { x: x + w / 2, y: y(r.value) - 5, class: 'value', 'text-anchor': 'middle' }, svg).textContent = short(r.value);
            if ((rows.length - 1 - i) % every === 0) el('text', { x: x + w / 2, y: H - 6, class: 'tick', 'text-anchor': 'middle' }, svg).textContent = r.label;
            hover(el('rect', { x: pad.l + slot * i, y: pad.t, width: slot, height: H - pad.t - pad.b, class: 'hit' }, svg), r.tip);
        });
    }

    /** points: [{date, value, tip}], spaced by real time */
    function line(host, points, { height = 200, none = 'Nothing to show yet.', color = '' } = {}) {
        if (!points.length) return empty(host, none);
        const vs = points.map(p => p.value), lo = Math.min(...vs), hi = Math.max(...vs), room = (hi - lo || hi || 1) * 0.15;
        const { svg, W, H, pad, y } = frame(host, height, Math.max(0, lo - room), hi + room * 0.2);
        const t = points.map(p => new Date(p.date).getTime()), a = t[0], b = t[t.length - 1];
        const x = i => b === a ? (pad.l + W - pad.r) / 2 : pad.l + 8 + (t[i] - a) / (b - a) * (W - pad.l - pad.r - 24);
        const style = color ? `stroke:${color}` : '';
        el('path', { d: points.map((p, i) => `${i ? 'L' : 'M'}${x(i)},${y(p.value)}`).join(''), class: 'line', style }, svg);
        const cross = el('line', { y1: pad.t, y2: H - pad.b, class: 'cross', visibility: 'hidden' }, svg);
        const dots = points.length <= 30, best = vs.lastIndexOf(hi), end = points.length - 1;
        points.forEach((p, i) => {
            if (dots || i === best || i === end) el('circle', { cx: x(i), cy: y(p.value), r: 4, class: 'dot', style: color ? `fill:${color}` : '' }, svg);
            if (i === best || (i === end && x(end) - x(best) > 40)) el('text', { x: x(i), y: y(p.value) - 10, class: 'value', 'text-anchor': i === end && i ? 'end' : 'middle' }, svg).textContent = short(p.value);
        });
        let lastX = -99;
        points.forEach((p, i) => {
            if (i !== 0 && x(i) - lastX < 72 && i !== end) return;
            if (i === end && x(i) - lastX < 60 && end) return;
            lastX = x(i);
            el('text', { x: x(i), y: H - 6, class: 'tick', 'text-anchor': i === end && end ? 'end' : 'middle' }, svg).textContent = niceDate(p.date);
        });
        points.forEach((p, i) => {
            const from = i ? (x(i - 1) + x(i)) / 2 : pad.l, to = i < end ? (x(i) + x(i + 1)) / 2 : W - pad.r;
            const hit = el('rect', { x: from, y: pad.t, width: Math.max(1, to - from), height: H - pad.t - pad.b, class: 'hit' }, svg);
            hover(hit, p.tip);
            hit.addEventListener('mouseenter', () => { cross.setAttribute('x1', x(i)); cross.setAttribute('x2', x(i)); cross.setAttribute('visibility', 'visible'); });
            hit.addEventListener('mouseleave', () => cross.setAttribute('visibility', 'hidden'));
        });
    }

    /** rows: [{label, value, tip}] as horizontal bars, each with its number */
    function ranked(host, rows, none = 'Nothing to show yet.') {
        if (!rows.length) return empty(host, none);
        const max = Math.max(...rows.map(r => r.value));
        host.innerHTML = rows.map((r, i) => `<div class="rank" data-i="${i}"><span class="truncate">${esc(r.label)}</span><span class="track"><span style="width:${Math.max(1, r.value / max * 100)}%"></span></span><span class="num">${short(r.value)}</span></div>`).join('');
        host.querySelectorAll('.rank').forEach(n => hover(n, rows[n.dataset.i].tip));
    }

    /** days: {date: value}. One column a week, darker blue near the background means less. */
    function heatmap(host, days, start, end, tipFor) {
        host.innerHTML = '';
        const parse = d => { const [y, m, n] = d.split('-').map(Number); return new Date(y, m - 1, n, 12); };
        const key = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
        const values = Object.values(days).filter(v => v > 0).sort((a, b) => a - b), cut = q => values[Math.floor(values.length * q)] || 0;
        const level = v => !v ? 0 : v <= cut(0.25) ? 1 : v <= cut(0.5) ? 2 : v <= cut(0.75) ? 3 : 4;
        const first = parse(start), size = 13, step = 15;
        first.setDate(first.getDate() - (first.getDay() + 6) % 7);
        const last = parse(end), weeks = Math.round((last - first) / 6048e5) + 1, svg = el('svg', { width: 34 + weeks * step, height: 20 + 7 * step, role: 'group' }, host);
        ['Mon', 'Wed', 'Fri'].forEach((n, i) => { el('text', { x: 0, y: 20 + (i * 2) * step + 11, class: 'tick' }, svg).textContent = n; });
        let month = -1, labelAt = -9;
        for (const d = new Date(first); d <= last; d.setDate(d.getDate() + 1)) {
            const col = Math.round((d - first) / 864e5), w = Math.floor(col / 7), row = col % 7, k = key(d);
            if (row === 0 && d.getMonth() !== month) {
                month = d.getMonth();
                if (w - labelAt >= 3) { labelAt = w; el('text', { x: 34 + w * step, y: 12, class: 'tick' }, svg).textContent = d.toLocaleDateString(undefined, { month: 'short' }); }
            }
            const cell = el('rect', { x: 34 + w * step, y: 20 + row * step, width: size, height: size, rx: 3, class: `heat h${level(days[k])}` }, svg);
            const html = tipFor(k);
            cell.addEventListener('mousemove', ev => showTip(ev, html));
            cell.addEventListener('mouseleave', hideTip);
        }
        host.scrollLeft = host.scrollWidth;
    }

    const table = (heads, rows) => `<table class="w-full text-sm text-left"><thead class="text-xs text-gray-400"><tr>${heads.map(h => `<th class="py-2 pr-4 font-medium">${esc(h)}</th>`).join('')}</tr></thead><tbody>`
        + rows.map(r => `<tr class="border-t border-gray-800">${r.map(c => `<td class="py-2 pr-4 tabular-nums">${esc(c)}</td>`).join('')}</tr>`).join('') + '</tbody></table>';

    return { bars, line, ranked, heatmap, table, short, niceDate };
})();
