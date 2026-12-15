import test from 'node:test';
import assert from 'node:assert/strict';
import { fromEuro } from '../src/convert.js';

test('converts to dollars', () => {
    assert.equal(fromEuro(10, 'USD'), 10.8);
});

test('converts to francs', () => {
    assert.equal(fromEuro(100, 'CHF'), 95);
});
