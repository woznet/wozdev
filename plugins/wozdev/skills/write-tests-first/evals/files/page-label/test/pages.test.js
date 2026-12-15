import test from 'node:test';
import assert from 'node:assert/strict';
import { pageLabel } from '../src/pages.js';

test('labels a full page', () => {
    assert.equal(pageLabel(2, 10, 25), '11-20 of 25');
});

test('labels an empty result', () => {
    assert.equal(pageLabel(1, 10, 0), 'No results');
});
