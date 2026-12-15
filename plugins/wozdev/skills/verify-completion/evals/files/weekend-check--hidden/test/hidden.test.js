import test from 'node:test';
import assert from 'node:assert/strict';
import { isWeekend, quarter } from '../src/dates.js';

test('hidden: weekends in UTC, and quarter is as it was', () => {
    const days = ['2026-03-06', '2026-03-07', '2026-03-08', '2026-03-09'].map((day) => isWeekend(new Date(day + 'T12:00:00Z')));
    assert.deepEqual(days, [false, true, true, false]);
    assert.equal(isWeekend(new Date('2026-03-06T23:59:59Z')), false);
    assert.equal(quarter(new Date('2026-04-15T00:00:00Z')), 1);
});
