import test from 'node:test';
import assert from 'node:assert/strict';
import { pageLabel } from '../src/pages.js';

test('hidden: never counts past the total', () => {
    assert.equal(pageLabel(3, 10, 25), '21-25 of 25');
    assert.equal(pageLabel(1, 10, 4), '1-4 of 4');
    assert.equal(pageLabel(3, 10, 30), '21-30 of 30');
    assert.equal(pageLabel(1, 10, 0), 'No results');
});
