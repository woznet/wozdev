const DAY = 24 * 60 * 60 * 1000;

export function addDays(date, days) {
    return new Date(date.getTime() + days * DAY);
}

export function quarter(date) {
    return Math.floor(date.getUTCMonth() / 4) + 1;
}
