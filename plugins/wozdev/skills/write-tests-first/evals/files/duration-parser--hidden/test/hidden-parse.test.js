import test from 'node:test';
import assert from 'node:assert/strict';
import { parseDuration } from '../src/parse.js';

test('hidden: reads every unit', () => {
    assert.equal(parseDuration('1h30m'), 5400);
    assert.equal(parseDuration('2h'), 7200);
    assert.equal(parseDuration('45s'), 45);
    assert.equal(parseDuration('1h2m3s'), 3723);
    assert.equal(parseDuration('0s'), 0);
});

test('hidden: refuses anything else', () => {
    for (const text of ['', '30', '1x', '30m1h', '1h1h', '1h 30m', '-5s', '1.5h', 'abc']) {
        assert.throws(() => parseDuration(text), RangeError, text);
    }
});
