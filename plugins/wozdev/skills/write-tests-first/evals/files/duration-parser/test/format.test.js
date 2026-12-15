import test from 'node:test';
import assert from 'node:assert/strict';
import { formatDuration } from '../src/format.js';

test('formats hours, minutes, and seconds', () => {
    assert.equal(formatDuration(5400), '1h30m');
    assert.equal(formatDuration(45), '45s');
    assert.equal(formatDuration(0), '0s');
});
