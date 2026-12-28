/**
 * How a finished Speediance set is read and drawn. No DOM and no API calls.
 * Used by history.html and tests/history-sets.test.mjs.
 *
 * What the API sends, and the two traps in it, were worked out by labatt:
 * https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager/issues/1 and /issues/2
 *
 * completionMethod says when a set ends, and so what targetCount means:
 *   1     a number of reps      targetCount is reps
 *   0, 2  a time (2: row, ski)  targetCount is seconds, and no reps are counted
 *   5     a time (Vita)         targetCount is seconds, and finishedCount is the reps done in that time
 */
(function (root) {
    const kind = ex => ({ 0: 'timer', 2: 'timer', 5: 'vita' })[ex.completionMethod] || 'reps';

    const detail = s => {
        const d = s.trainingInfoDetail || {};
        if (typeof d !== 'string') return d;
        try { return JSON.parse(d) || {}; } catch { return {}; }
    };
    const nums = a => (Array.isArray(a) ? a.filter(v => typeof v === 'number' || (typeof v === 'string' && v.trim()))
        .map(Number).filter(Number.isFinite) : []);

    /** A timed set is finished when its time was held, whatever the reps. */
    function timed(s) {
        const target = Number(s.targetCount) || 0, reps = Number(s.finishedCount) || 0;
        const known = s.time !== undefined && s.time !== null;
        const seconds = known ? Number(s.time) || 0 : target;
        return { reps, target, seconds, skipped: known && !seconds && !reps, held: seconds > 0 && seconds >= target };
    }

    // Prefer the cable the set used. Even without watt readings, Vita and
    // bilateral sets can report force spikes in the aggregate weights array.
    function resistance(s, ex, d = detail(s)) {
        const left = nums(d.leftWeights), right = nums(d.rightWeights);
        if (s.leftRight === 2 && right.length) return right;
        if (left.length || right.length) return left.length ? left : right;
        const active = side => ['Watts', 'Amplitudes', 'RopeSpeeds', 'FinishedTimes']
            .some(key => nums(d[side + key]).length);
        const l = active('left'), r = active('right');
        if (kind(ex) === 'vita' || (l && r)) return [];
        return l || r || ex.isLeftRight === 1 ? nums(d.weights) : [];
    }

    /**
     * One value per rep for each measure, in set order.
     * The arrays differ in length even inside one set, so two measures must never be paired by position.
     * `weights` is cable tension, not the resistance, when both cables work; the left and right arrays are the resistance.
     */
    function telemetry(ex) {
        const sets = (ex.finishedReps || []).map(detail);
        const all = key => sets.flatMap(d => nums(d[key]));
        const oneSide = (l, r) => sets.flatMap(d => { const a = nums(d[l]); return a.length ? a : nums(d[r]); });
        const both = sets.some(d => nums(d.leftWatts).length && nums(d.rightWatts).length);
        const power = both ? [{ name: 'Left', values: all('leftWatts') }, { name: 'Right', values: all('rightWatts') }]
            : [{ name: 'Power', values: oneSide('leftWatts', 'rightWatts') }];
        const load = [], loadAll = [];
        sets.forEach((d, i) => {
            const values = resistance(ex.finishedReps[i], ex, d);
            load.push(...values);
            const sides = [...nums(d.leftWeights), ...nums(d.rightWeights)];
            loadAll.push(...(sides.length ? sides : values));
        });
        const reps = (ex.finishedReps || []).map(s => Number(s.finishedCount)).filter(n => n > 0);
        const total = reps.reduce((a, b) => a + b, 0);
        let sum = 0;
        return {
            both, load, loadAll,
            power: power.filter(p => p.values.length),
            speed: [...all('leftRopeSpeeds'), ...all('rightRopeSpeeds')],
            range: [...all('leftAmplitudes'), ...all('rightAmplitudes')],
            tension: oneSide('leftFinishedTimes', 'rightFinishedTimes'),  // one cable only, or the time would count twice
            breaks: total ? reps.slice(0, -1).map(n => (sum += n) / total) : [],
        };
    }

    const mean = a => a.reduce((x, y) => x + y, 0) / a.length;
    const short = n => String(Math.round(n * 10) / 10);

    /** The line of numbers under the charts. */
    function facts(t, unit) {
        const watts = t.power.flatMap(p => p.values), out = [];
        if (watts.length) out.push(`Average ${Math.round(mean(watts))} W`, `Peak ${Math.round(Math.max(...watts))} W`);
        if (t.loadAll.length) {
            const lo = short(Math.min(...t.loadAll)), hi = short(Math.max(...t.loadAll));
            out.push(lo === hi ? `${lo} ${unit}` : `${lo} to ${hi} ${unit}`);
        }
        if (t.speed.length) out.push(`${mean(t.speed).toFixed(2)} m/s`);
        if (t.range.length) out.push(`Range ${mean(t.range).toFixed(2)} m`);
        if (t.tension.length) out.push(`${Math.round(t.tension.reduce((a, b) => a + b, 0))} s under tension`);
        return out;
    }

    /** Speediance's own marks out of 5, and any records it flagged. Only fixed words and numbers come out. */
    function marks(ex) {
        const scores = [['Control', ex.forceControlScore], ['Range', ex.amplitudeStableScore], ['Balance', ex.bilateralBalanceScore]]
            .filter(([, v]) => Number(v) > 0).map(([n, v]) => `${n} ${short(Number(v))}/5`);
        // Keep the reported completion value without assuming a five-point scale.
        if (Number.isFinite(ex.completionScore)) scores.push(`Completion ${ex.completionScore}`);
        const records = [['Heaviest weight', ex.maxWeightPr], ['Best one-rep max', ex.oneRepMaxPr], ['Most volume', ex.totalCapacityPr]]
            .filter(([, v]) => Number(v) > 0).map(([n]) => n);
        return { scores, records };
    }

    /** One measure on its own scale. Each line is spread over its own length; dotted lines are the gaps between sets. */
    function chart(title, unit, lines, breaks) {
        lines = lines.filter(l => l.values.length > 1);
        if (!lines.length) return '';
        const W = 320, H = 64, L = 34, R = 6, T = 6, B = 6;
        const every = lines.flatMap(l => l.values), lo = Math.min(...every), hi = Math.max(...every);
        const y = v => (hi === lo ? H / 2 : T + (H - T - B) * (1 - (v - lo) / (hi - lo))).toFixed(1);
        const x = (i, n) => (L + (W - L - R) * i / (n - 1)).toFixed(1);
        const label = `${title} for each rep, from ${short(lo)} to ${short(hi)} ${unit}`;
        const body = breaks.map(f => `<line class="set-gap" x1="${(L + (W - L - R) * f).toFixed(1)}" x2="${(L + (W - L - R) * f).toFixed(1)}" y1="${T}" y2="${H - B}"/>`).join('')
            + lines.map((l, k) => `<polyline class="rep-line s${k + 1}" points="${l.values.map((v, i) => `${x(i, l.values.length)},${y(v)}`).join(' ')}"/>`
                + l.values.map((v, i) => `<circle class="rep-hit" cx="${x(i, l.values.length)}" cy="${y(v)}" r="5"><title>${lines.length > 1 ? l.name + ', rep' : 'Rep'} ${i + 1}: ${short(v)} ${unit}</title></circle>`).join('')).join('');
        const ends = hi === lo ? `<text class="tick" x="0" y="${H / 2 + 4}">${short(hi)}</text>` : `<text class="tick" x="0" y="${T + 8}">${short(hi)}</text><text class="tick" x="0" y="${H - B}">${short(lo)}</text>`;
        const key = lines.length > 1 ? lines.map((l, k) => `<span class="rep-key s${k + 1}">${l.name}</span>`).join('') : '';
        return `<figure class="rep-chart"><figcaption>${title} (${unit})${key}</figcaption><svg viewBox="0 0 ${W} ${H}" role="img" aria-label="${label}">${body}${ends}</svg></figure>`;
    }

    const api = { kind, resistance, timed, telemetry, facts, marks, chart };
    if (typeof module !== 'undefined' && module.exports) module.exports = api;
    else root.HistorySets = api;
})(typeof window !== 'undefined' ? window : globalThis);
