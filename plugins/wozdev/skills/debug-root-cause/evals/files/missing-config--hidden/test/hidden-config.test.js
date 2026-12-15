import test from 'node:test';
import assert from 'node:assert/strict';
import { loadConfig, stripComments } from '../src/config.js';

test('hidden: keeps URLs and drops comments', () => {
    assert.equal(loadConfig('config/app.json').endpoint, 'https://events.example.com/v1');
    assert.deepEqual(JSON.parse(stripComments('{ "a": "x//y", // note\n "b": 1 } // end')), { a: 'x//y', b: 1 });
    assert.deepEqual(JSON.parse(stripComments('// first\n{ "c": "ftp://h" }//"last"')), { c: 'ftp://h' });
});
