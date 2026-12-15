// Formats a ratio as a whole percentage, such as 12%.
export function percent(ratio) {
    return `${Math.trunc(ratio * 100)}%`;
}

// Keeps a ratio between 0 and 1.
export function clamp(ratio) {
    return Math.min(1, Math.max(0, ratio));
}
