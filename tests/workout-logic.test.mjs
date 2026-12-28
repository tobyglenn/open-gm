/**
 * Node.js unit tests for static/workout-logic.js
 * Run with: node --test tests/workout-logic.test.mjs
 * Requires Node.js >= 18 (built-in test runner).
 */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const {
    PRESET_RULES,
    getRules,
    validateAndClamp,
    lbsToKg,
    kgToLbs,
    parseImportedSets,
    buildExportJSON, importExercise, preferredVariant,
} = require(path.join(__dirname, '..', 'static', 'workout-logic.js'));

// ---------------------------------------------------------------------------
// PRESET_RULES sanity checks
// ---------------------------------------------------------------------------
test('PRESET_RULES has four entries', () => {
    const keys = Object.keys(PRESET_RULES);
    assert.deepEqual(keys.sort(), ['-1', '1', '3', '5'].sort());
});

test('Gain Muscle RM range is 9-13', () => {
    assert.equal(PRESET_RULES['1'].minW, 9);
    assert.equal(PRESET_RULES['1'].maxW, 13);
});

test('Stamina RM range is 15-20', () => {
    assert.equal(PRESET_RULES['3'].minW, 15);
    assert.equal(PRESET_RULES['3'].maxW, 20);
});

test('Strength RM range is 4-9', () => {
    assert.equal(PRESET_RULES['5'].minW, 4);
    assert.equal(PRESET_RULES['5'].maxW, 9);
});

// ---------------------------------------------------------------------------
// getRules — metric
// ---------------------------------------------------------------------------
test('getRules metric dual-handle (separate cables): minW=3.5, maxW=100, step=0.5', () => {
    const ex = { selectedPresetId: -1, isUnilateral: false, isBarbell: false };
    const r = getRules(ex, 0);
    assert.equal(r.minW, 3.5);
    assert.equal(r.maxW, 100);
    assert.equal(r.step, 0.5);
    assert.equal(r.label, 'KG');
});

test('getRules metric barbell (both cables joined): minW=7, maxW=100', () => {
    const ex = { selectedPresetId: -1, isUnilateral: false, isBarbell: true };
    const r = getRules(ex, 0);
    assert.equal(r.minW, 7);
    assert.equal(r.maxW, 100);
});

test('getRules metric unilateral: minW=3.5, maxW=50', () => {
    const ex = { selectedPresetId: -1, isUnilateral: true, isBarbell: false };
    const r = getRules(ex, 0);
    assert.equal(r.minW, 3.5);
    assert.equal(r.maxW, 50);
});

// ---------------------------------------------------------------------------
// getRules — imperial
// ---------------------------------------------------------------------------
test('getRules imperial bilateral: minW=15, maxW=220, label=LBS', () => {
    const ex = { selectedPresetId: -1, isUnilateral: false };
    const r = getRules(ex, 1);
    assert.equal(r.minW, 15);
    assert.equal(r.maxW, 220);
    assert.equal(r.label, 'LBS');
});

test('getRules imperial unilateral: minW=8, maxW=110', () => {
    const ex = { selectedPresetId: -1, isUnilateral: true };
    const r = getRules(ex, 1);
    assert.equal(r.minW, 8);
    assert.equal(r.maxW, 110);
});

// ---------------------------------------------------------------------------
// getRules — RM presets (should not be affected by userUnit)
// ---------------------------------------------------------------------------
test('getRules Gain Muscle preset returns RM rules regardless of unit', () => {
    const ex = { selectedPresetId: 1, isUnilateral: false };
    const rMetric = getRules(ex, 0);
    const rImperial = getRules(ex, 1);
    assert.equal(rMetric.minW, 9);
    assert.equal(rImperial.minW, 9);
    assert.equal(rMetric.label, 'RM');
});

// ---------------------------------------------------------------------------
// validateAndClamp
// ---------------------------------------------------------------------------
test('validateAndClamp: value below min is raised to min', () => {
    assert.equal(validateAndClamp(3.0, 3.5, 100, 0.5), 3.5);
});

test('validateAndClamp: value above max is lowered to max', () => {
    assert.equal(validateAndClamp(110, 3.5, 100, 0.5), 100);
});

test('validateAndClamp: value snapped to nearest 0.5 step', () => {
    assert.equal(validateAndClamp(5.3, 3.5, 100, 0.5), 5.5);
    assert.equal(validateAndClamp(5.1, 3.5, 100, 0.5), 5.0);
    assert.equal(validateAndClamp(4.75, 3.5, 100, 0.5), 5.0);
});

test('validateAndClamp: NaN is replaced with min', () => {
    assert.equal(validateAndClamp(NaN, 3.5, 100, 0.5), 3.5);
});

test('validateAndClamp: integer step works normally', () => {
    assert.equal(validateAndClamp(8, 9, 13, 1), 9);   // below min → min
    assert.equal(validateAndClamp(13, 9, 13, 1), 13); // at max → max
    assert.equal(validateAndClamp(11, 9, 13, 1), 11); // in range → unchanged
});

// ---------------------------------------------------------------------------
// lbsToKg
// ---------------------------------------------------------------------------
test('lbsToKg: 100 lbs → 45.5 kg', () => {
    assert.equal(lbsToKg(100), 45.5);
});

test('lbsToKg: 50 lbs → 22.5 kg', () => {
    assert.equal(lbsToKg(50), 22.5);
});

test('lbsToKg: result is multiple of 0.5', () => {
    for (const lbs of [10, 25, 55, 80, 110, 200]) {
        const kg = lbsToKg(lbs);
        assert.equal(kg % 0.5, 0, `lbsToKg(${lbs})=${kg} is not multiple of 0.5`);
    }
});

// ---------------------------------------------------------------------------
// kgToLbs
// ---------------------------------------------------------------------------
test('kgToLbs: 45.5 kg → 100 lbs', () => {
    assert.equal(kgToLbs(45.5), 100);
});

test('kgToLbs: 22.5 kg → 50 lbs', () => {
    assert.equal(kgToLbs(22.5), 50);
});

test('kgToLbs: returns integer', () => {
    assert.equal(Number.isInteger(kgToLbs(20)), true);
    assert.equal(Number.isInteger(kgToLbs(35.5)), true);
});

// ---------------------------------------------------------------------------
// round-trip: lbs → kg → lbs
// ---------------------------------------------------------------------------
test('LBS round-trip within 1 lb for typical values', () => {
    for (const lbs of [10, 25, 50, 55, 100, 110, 150, 200, 220]) {
        const kg = lbsToKg(lbs);
        const lbsBack = kgToLbs(kg);
        assert.ok(
            Math.abs(lbsBack - lbs) <= 1,
            `Round-trip fail: ${lbs} lbs → ${kg} kg → ${lbsBack} lbs (diff > 1)`
        );
    }
});

// ---------------------------------------------------------------------------
// parseImportedSets
// ---------------------------------------------------------------------------
test('parseImportedSets: bilateral — sets unchanged', () => {
    const sets = [{ reps: 10, weight: 20 }, { reps: 8, weight: 25 }];
    const result = parseImportedSets(sets, false, false);
    assert.equal(result.length, 2);
});

test('parseImportedSets: unilateral not expanded — 3 sets become 6', () => {
    const sets = [
        { reps: 10, weight: 6 },
        { reps: 10, weight: 6 },
        { reps: 8, weight: 7 },
    ];
    const result = parseImportedSets(sets, true, false);
    assert.equal(result.length, 6);
});

test('parseImportedSets: unilateral already expanded — 6 sets stay 6 (no doubling)', () => {
    const sets = [
        { reps: 10, weight: 6 }, { reps: 10, weight: 6 }, // L1, R1
        { reps: 10, weight: 6 }, { reps: 10, weight: 6 }, // L2, R2
        { reps: 8,  weight: 7 }, { reps: 8,  weight: 7 }, // L3, R3
    ];
    const result = parseImportedSets(sets, true, true);
    assert.equal(result.length, 6);
});

test('parseImportedSets: returns copies, not original references', () => {
    const sets = [{ reps: 10, weight: 20 }];
    const result = parseImportedSets(sets, false, false);
    result[0].reps = 99;
    assert.equal(sets[0].reps, 10); // original unchanged
});

// ---------------------------------------------------------------------------
// buildExportJSON
// ---------------------------------------------------------------------------
test('buildExportJSON: includes preset field', () => {
    const workoutData = [{
        groupId: 1,
        title: 'Bench Press',
        selectedPresetId: 1,
        isUnilateral: false,
        sets: [{ reps: 10, weight: 12, mode: 1, rest: 60 }]
    }];
    const result = buildExportJSON(workoutData, 'My Workout');
    assert.equal(result.exercises[0].preset, 1);
});

test('buildExportJSON: unilateral exercise has isUnilateralExpanded=true', () => {
    const workoutData = [{
        groupId: 2,
        title: 'Single Arm Row',
        selectedPresetId: -1,
        isUnilateral: true,
        sets: [
            { reps: 10, weight: 6, mode: 1, rest: 45 },
            { reps: 10, weight: 6, mode: 1, rest: 45 },
        ]
    }];
    const result = buildExportJSON(workoutData, 'Test');
    assert.equal(result.exercises[0].isUnilateralExpanded, true);
});

test('buildExportJSON: bilateral exercise has isUnilateralExpanded=false', () => {
    const workoutData = [{
        groupId: 3,
        title: 'Squat',
        selectedPresetId: -1,
        isUnilateral: false,
        sets: [{ reps: 10, weight: 20, mode: 1, rest: 60 }]
    }];
    const result = buildExportJSON(workoutData, 'Test');
    assert.equal(result.exercises[0].isUnilateralExpanded, false);
});

test('buildExportJSON: name is used', () => {
    const result = buildExportJSON([], 'Leg Day');
    assert.equal(result.name, 'Leg Day');
});

test('buildExportJSON: fallback name when empty', () => {
    const result = buildExportJSON([], '');
    assert.equal(result.name, 'Custom Workout');
});

const coachMeta = {variants:[{id:5, coachId:1}, {id:7, coach:{id:31}}], isUnilateral:true};
test('Portable exercises preserve a timed target, RM zero preset, coach, and zero rest', () => {
    const entry = {exercise_id:44, preset_id:0, variant_id:5, both_sides_listed:true,
        sets:[{reps:75, weight:7, unit:'sec', rest:0, mode:2},{reps:80, weight:8, unit:'sec', rest:0, mode:2}]};
    const imported = importExercise(entry, coachMeta, 'kg', 'lbs');
    assert.equal(imported.selectedVariantId, 5);
    assert.equal(imported.selectedPresetId, 0);
    assert.deepEqual(imported.sets, entry.sets);
    const out = buildExportJSON([imported], 'Plan', 'lbs');
    assert.equal(out.unit, 'lbs');
    assert.equal(out.exercises[0].variant_id, 5);
    assert.deepEqual(importExercise(out.exercises[0], coachMeta, 'lbs', 'kg').sets, entry.sets);
});
test('New coach default, legacy expansion and cross-unit conversion work together', () => {
    assert.equal(preferredVariant(coachMeta.variants), 7);
    const x = importExercise({id:57, sets:[{reps:12, weight:20}]},coachMeta,'kg','lbs');
    assert.equal(x.selectedVariantId, 7);
    assert.equal(x.sets.length, 2);
    assert.equal(x.sets[0].weight,44);
    x.sets[0].weight = 1;
    assert.equal(x.sets[1].weight,44);
});
test('Vita levels are never converted and unavailable movements remain exportable', () => {
    const entry = {id:28, title:'Old move', level:true, sets:[{reps:900,weight:8}]};
    const x = importExercise(entry,{variants:[]},'lbs','kg');
    assert.equal(x.unavailable,true);
    assert.equal(x.sets[0].weight,8);
    assert.equal(x.title,entry.title);
    assert.equal(buildExportJSON([x],'Legacy','kg').exercises[0].level,true);
    assert.throws(() => importExercise({...entry,sets:[{reps:8,weight:11}]},coachMeta));
});
test('Reject malformed imports before replacing the current workout', () => {
    for (const record of [{reps:0},{reps:1,weight:Infinity},{reps:5,mode:4},{reps:4,rest:-1},{reps:4.1}]) {
        assert.throws(() => importExercise({id:1,sets:[record]}, coachMeta));
    }
    assert.throws(() => importExercise({id:1,sets:[{reps:3}]},coachMeta,'oz','kg'));
    assert.throws(() => importExercise({id:1,sets:[]},coachMeta));
});
