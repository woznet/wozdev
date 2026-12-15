const MAX_LENGTH = 4000;

// Turns a title into the last part of an article's address.
export function slugify(title) {
    const slug = title
        .normalize('NFKD')
        .replace(/[\u0300-\u036f]/g, '')
        .toLowerCase()
        .replace(/&/g, ' and ')
        .replace(/[^a-z0-9]+/g, '-')
        .replace(/^-+|-+$/g, '');
    if (slug.length <= MAX_LENGTH) {
        return slug;
    }
    return slug.slice(0, MAX_LENGTH).replace(/-[^-]*$/, '');
}
