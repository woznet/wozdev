import test from 'node:test';
import assert from 'node:assert/strict';
import { slug, titleCase } from '../src/text.js';

test('hidden: slug joins all words and titleCase is as it was', () => {
    assert.equal(slug('One Two Three Four'), 'one-two-three-four');
    assert.equal(titleCase('lord of the rings'), 'Lord Of The Rings');
});
