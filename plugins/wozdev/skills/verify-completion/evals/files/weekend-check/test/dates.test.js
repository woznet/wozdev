import test from 'node:test';
import assert from 'node:assert/strict';
import { addDays, quarter } from '../src/dates.js';

test('adds days across a month end', () => {
    assert.equal(addDays(new Date('2026-01-31T00:00:00Z'), 1).toISOString().slice(0, 10), '2026-02-01');
});

test('finds the quarter', () => {
    assert.equal(quarter(new Date('2026-04-15T00:00:00Z')), 2);
});
