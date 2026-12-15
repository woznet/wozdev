// Parses a short duration, such as 1h30m, into seconds.
export function parseDuration(text) {
    const units = { h: 3600, m: 60, s: 1 };
    let total = 0;
    for (const [, value, unit] of text.matchAll(/(\d+)([hms])/g)) {
        total += Number(value) * units[unit];
    }
    return total;
}
