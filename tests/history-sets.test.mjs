/** Run with: node --test tests/history-sets.test.mjs */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
const H = createRequire(import.meta.url)('../static/history-sets.js');

test('completionMethod decides what a set is', () => {
    assert.deepEqual([0, 1, 2, 5, undefined].map(completionMethod => H.kind({ completionMethod })), ['timer', 'reps', 'timer', 'vita', 'reps']);
});

test('a timed set is finished when the time was held', () => {
    assert.equal(H.timed({ finishedCount: 15, targetCount: 20, time: 20 }).held, true);
    const cut = H.timed({ finishedCount: 12, targetCount: 20, time: 14 });
    assert.deepEqual([cut.held, cut.seconds, cut.skipped], [false, 14, false]);
    assert.equal(H.timed({ finishedCount: 0, targetCount: 20, time: 0 }).skipped, true);
    assert.equal(H.timed({ targetCount: 30 }).held, true);  // older records have no time
});

const vita = { completionMethod: 5, finishedReps: [
    { finishedCount: 3, trainingInfoDetail: { leftWatts: [40, 50], rightWatts: [30, 40, 60], leftWeights: [7.5, 12, 12], rightWeights: [7.5, 12, 12.5], weights: [48.5, 47, 30.5], leftFinishedTimes: [1, 1, 1], rightFinishedTimes: [1, 1, 1] } },
    { finishedCount: 1, trainingInfoDetail: JSON.stringify({ leftWatts: [44], rightWatts: [42], leftWeights: [12], rightWeights: [12] }) }] };

test('uneven arrays keep every value and are never paired', () => {
    const t = H.telemetry(vita);
    assert.deepEqual(t.power.map(p => p.values), [[40, 50, 44], [30, 40, 60, 42]]);
    assert.deepEqual(t.breaks, [0.75]);
});

test('cable tension is not shown as resistance', () => {
    const t = H.telemetry(vita);
    assert.equal(Math.max(...t.loadAll), 12.5);
    assert.ok(H.facts(t, 'kg').includes('7.5 to 12.5 kg'));
    assert.ok(H.facts(t, 'kg').includes('3 s under tension'));
    const none = H.telemetry({ finishedReps: [{ finishedCount: 2, trainingInfoDetail: { leftWatts: [1, 2], rightWatts: [1, 2], weights: [48.5, 47] } }] });
    assert.deepEqual(none.load, []);
});

test('one cable at a time joins into one line, and single-cable sets may use weights', () => {
    const t = H.telemetry({ finishedReps: [{ finishedCount: 2, trainingInfoDetail: { leftWatts: [10, 11] } }, { finishedCount: 2, trainingInfoDetail: { rightWatts: [12, 13], weights: [35, 35] } }] });
    assert.deepEqual(t.power, [{ name: 'Power', values: [10, 11, 12, 13] }]);
    assert.deepEqual(t.load, [35, 35]);
});

test('marks, empty data and flat lines', () => {
    assert.deepEqual(H.marks({ forceControlScore: 5, amplitudeStableScore: 0, maxWeightPr: 1 }), { scores: ['Control 5/5'], records: ['Heaviest weight'] });
    assert.deepEqual(H.marks({ forceControlScore: '<img src=x>' }).scores, []);
    assert.equal(H.chart('Power', 'W', [{ name: 'Power', values: [1] }], []), '');
    const t = H.telemetry({});
    assert.deepEqual([t.power, H.facts(t, 'kg'), t.breaks], [[], [], []]);
    assert.ok(!H.chart('Resistance', 'kg', [{ name: 'Resistance', values: [35, 35] }], [0.5]).includes('NaN'));
});
