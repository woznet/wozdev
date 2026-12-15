import { readFileSync } from 'node:fs';

// The config files may hold // comments, which JSON does not allow.
export function stripComments(text) {
    return text.replace(/\/\/.*$/gm, '');
}

export function loadConfig(path) {
    try {
        return JSON.parse(stripComments(readFileSync(path, 'utf8')));
    } catch {
        throw new Error(`Config file not found: ${path}`);
    }
}
