import test from 'node:test';
import assert from 'node:assert/strict';
import { roundCents } from '../src/money.js';

test('rounds half a cent up', () => {
    assert.equal(roundCents(1.005), 1.01);
    assert.equal(roundCents(2.344), 2.34);
});
