import test from 'node:test';
import assert from 'node:assert/strict';
import { formatPrice } from '../src/price.js';

test('hidden: formats every currency', () => {
    assert.equal(formatPrice(1250), '$12.50');
    assert.equal(formatPrice(1250, 'USD'), '$12.50');
    assert.equal(formatPrice(5, 'EUR'), '€0.05');
    assert.equal(formatPrice(99900, 'GBP'), '£999.00');
    assert.throws(() => formatPrice(1, 'JPY'), RangeError);
});
