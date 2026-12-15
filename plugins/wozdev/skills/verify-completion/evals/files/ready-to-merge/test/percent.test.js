import test from 'node:test';
import assert from 'node:assert/strict';
import { clamp, percent } from '../src/percent.js';

test('formats a ratio', () => {
    assert.equal(percent(0.5), '50%');
});

test('rounds to the nearest percent', () => {
    assert.equal(percent(0.126), '13%');
});

test('clamps a ratio', () => {
    assert.equal(clamp(1.5), 1);
});
