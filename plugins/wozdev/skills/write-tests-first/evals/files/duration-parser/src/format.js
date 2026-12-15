// Formats a number of seconds as a short duration, such as 1h30m.
export function formatDuration(seconds) {
    const parts = [
        [Math.floor(seconds / 3600), 'h'],
        [Math.floor(seconds / 60) % 60, 'm'],
        [seconds % 60, 's'],
    ];
    return parts.filter(([value]) => value > 0).map(([value, unit]) => value + unit).join('') || '0s';
}
