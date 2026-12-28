/** Shared by every page. */
function esc(v) {
    return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/** An edit started under another account or unit must be reviewed again. */
function managerFetch(path, options = {}) {
    const url = new URL(path, location.href);
    if (url.origin !== location.origin) throw new Error('This action must use the current Open Manager.');
    const headers = new Headers(options.headers);
    if (window.OPEN_GM_SESSION) headers.set('X-OpenGM-Session', window.OPEN_GM_SESSION);
    return fetch(url, { ...options, headers, redirect: 'error' });
}

document.addEventListener('DOMContentLoaded', () => {
    for (const form of document.forms) {
        if (form.method.toUpperCase() !== 'POST' || new URL(form.action).origin !== location.origin) continue;
        const revision = document.createElement('input');
        revision.type = 'hidden';
        revision.name = '_session_revision';
        revision.value = window.OPEN_GM_SESSION || '';
        form.append(revision);
    }
});

/** Calls the app's API. Throws an Error whose message can be shown as it is. */
async function api(path, { method, body } = {}) {
    let res;
    try {
        res = await managerFetch(window.BASE + '/api/v1' + path, {
            method: method || (body === undefined ? 'GET' : 'POST'),
            headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
            body: body === undefined ? undefined : JSON.stringify(body),
        });
    } catch { throw new Error('Open Manager did not answer. Is it still running?'); }
    const data = await res.json().catch(() => null);
    if (data === null) throw new Error('Open Manager returned an unexpected response. Reload and check your sign-in.');
    if (!res.ok) throw new Error(data.error || `Something went wrong (${res.status}).`);
    return data;
}
