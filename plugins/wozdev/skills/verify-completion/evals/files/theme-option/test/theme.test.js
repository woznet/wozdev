import test from 'node:test';
import assert from 'node:assert/strict';
import { bannerBackground } from '../src/theme.js';

test('uses the theme', () => {
    assert.equal(bannerBackground(), '#ffffff');
    assert.equal(bannerBackground({ theme: 'dark' }), '#111111');
});

test('an explicit colour wins', () => {
    assert.equal(bannerBackground({ theme: 'dark', colour: 'teal' }), 'teal');
});
