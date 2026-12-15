import test from 'node:test';
import assert from 'node:assert/strict';
import { titleCase } from '../src/text.js';

test('capitalizes words', () => {
    assert.equal(titleCase('big dog'), 'Big Dog');
});

test('keeps short words inside a title lowercase', () => {
    assert.equal(titleCase('lord of the rings'), 'Lord of the Rings');
});
