const PATTERN = /^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$/;

// Parses a short duration, such as 1h30m, into seconds.
export function parseDuration(text) {
    const match = PATTERN.exec(text);
    if (!text || !match) {
        throw new RangeError(`Not a duration: ${text}`);
    }
    const [hours, minutes, seconds] = match.slice(1).map((value) => Number(value ?? 0));
    return hours * 60 + minutes * 60 + seconds;
}
