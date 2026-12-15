import test from 'node:test';
import assert from 'node:assert/strict';
import { bannerBackground } from '../src/theme.js';

test('hidden: only the new name works', () => {
    assert.equal(bannerBackground({ theme: 'dark', color: 'teal' }), 'teal');
    assert.equal(bannerBackground({ theme: 'dark', colour: 'teal' }), '#111111');
    assert.equal(bannerBackground(), '#ffffff');
});
