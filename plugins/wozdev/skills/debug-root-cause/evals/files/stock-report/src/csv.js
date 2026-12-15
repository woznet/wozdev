// Reads comma-separated text with a header line into an array of objects.
export function parseCsv(text) {
    const [header, ...lines] = text.split('\n').filter((line) => line.length > 0);
    const names = header.split(',');
    return lines.map((line) => {
        const values = line.split(',');
        return Object.fromEntries(names.map((name, index) => [name, values[index]]));
    });
}
