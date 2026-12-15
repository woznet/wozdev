import test from 'node:test';
import assert from 'node:assert/strict';
import { formatPrice } from '../src/price.js';

test('formats dollars', () => {
    assert.equal(formatPrice(1250), '$12.50');
});
