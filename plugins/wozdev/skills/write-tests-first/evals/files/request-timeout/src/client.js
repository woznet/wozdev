import { readFileSync } from 'node:fs';

const defaults = JSON.parse(readFileSync(new URL('../config/defaults.json', import.meta.url), 'utf8'));

// The settings for one request: the defaults, with any overrides on top.
export function requestSettings(overrides = {}) {
    return { ...defaults, ...overrides };
}
