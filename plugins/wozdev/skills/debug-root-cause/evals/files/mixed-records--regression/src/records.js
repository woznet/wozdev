const MAX_RECORDS = 1000;
const store = new Map();

function keyFor(type, id) {
    return type + id;
}

export function save(type, id, record) {
    if (store.size >= MAX_RECORDS) {
        store.delete(store.keys().next().value);
    }
    store.set(keyFor(type, id), record);
}

export function find(type, id) {
    return store.get(keyFor(type, id)) ?? null;
}
