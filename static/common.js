/** Shared by every page. */
function esc(v) {
    return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/** Calls the app's API. Throws an Error whose message can be shown as it is. */
async function api(path, { method, body } = {}) {
    let res;
    try {
        res = await fetch(window.BASE + '/api/v1' + path, {
            method: method || (body === undefined ? 'GET' : 'POST'),
            headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
            body: body === undefined ? undefined : JSON.stringify(body),
        });
    } catch { throw new Error('Open Manager did not answer. Is it still running?'); }
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `Something went wrong (${res.status}).`);
    return data;
}
