(() => {
    'use strict';
    const $ = id => document.getElementById(id);
    const settings = $('browse').dataset;
    const list = values => Array.isArray(values) ? values : [];
    const devices = new Set(list(JSON.parse(settings.devices || '[]')).map(String));
    const accessories = new Set(list(JSON.parse(settings.accessories || '[]')).map(String));
    const equipment = devices.size || accessories.size;
    const pounds = settings.unit === '1';
    const levels = {1: 'Beginner', 2: 'Intermediate', 3: 'Advanced'};
    const machines = {1: 'Gym Monster', 2: 'Gym Pal', 3: 'Velonix'};
    const tabs = [$('tabWorkouts'), $('tabPrograms')];
    const sources = ['courses', 'programs'].map((path, index) => ({
        path, program: index === 1, label: index ? 'programs' : 'workouts',
        items: new Map(), page: 1, more: true, loading: false, limit: 40, filters: {}
    }));
    const fields = ['browseSearch','browseCategory','browseDifficulty','browseLength',
                    'browseEquipment','browseFavorites','browseInactive'].map($);
    const course = $('courseModal'), program = $('programModal');
    let active, expired = false, saving = false;
    const details = new Map();

    function node(tag, text, className) {
        const el = document.createElement(tag);
        if (text != null) el.textContent = text;
        if (className) el.className = className;
        return el;
    }
    function button(text, handler, cls = 'manager-action') {
        const el = node('button', text, cls);
        el.type = 'button';
        el.addEventListener('click', handler);
        return el;
    }
    function link(text, suffix) {
        const el = node('a', text, 'hub-link');
        el.href = window.BASE + suffix;
        return el;
    }
    function endSession(status) {
        expired = true;
        for (const dialog of [course, program]) {
            details.get(dialog)?.controller.abort();
            dialog.close();
        }
        for (const source of sources) source.items.clear();
        for (const field of [...fields, ...tabs]) field.disabled = true;
        $('browseResults').replaceChildren();
        $('browseCount').textContent = '';
        $('browseMore').hidden = $('browseReset').hidden = true;
        const login = status === 401;
        const action = link(login ? 'Sign in' : 'Reload', login ? '/settings' : '/browse');
        $('browseNotice').replaceChildren(node('p', login ? 'Sign in again to browse.' :
            'Your account or weight unit changed. Reload to see the current catalog.'), action);
        action.focus();
    }
    async function request(path, options = {}) {
        const response = await managerFetch(window.BASE + '/api/' + path, {cache: 'no-store', ...options});
        if (response.status === 401 || (response.status === 409 && !options.method)) endSession(response.status);
        const value = await response.json().catch(() => null);
        if (!response.ok || !value || typeof value !== 'object' || Array.isArray(value))
            throw Object.assign(new Error('Catalog request failed'), {status: response.status});
        return value;
    }
    const yes = value => [true, 1, '1', 'true'].includes(value);
    const names = values => list(values).map(x => x.categoryName || x.name).filter(Boolean);
    const categories = item => [...new Set([...names(item.categoryList), item.categoryName].filter(Boolean))];
    const title = item => item.courseTitle || item.name;
    const level = item => levels[item.difficultyId] || 'Other';
    const normalized = text => String(text).normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
    function matchesEquipment(item) {
        const type = String(item.deviceType ?? '');
        if (devices.size && type && type !== '1001' && String(item.isUseDevice) !== '0' && !devices.has(type)) return false;
        return !accessories.size || String(item.accessories || '').split(',').map(x => x.trim())
            .every(id => !id || id === '0' || accessories.has(id));
    }
    function lengthGroup(item) {
        const n = Number(active.program ? item.weekCount : item.durationMinute);
        if (!(n > 0)) return '';
        return active.program ? (n <= 2 ? 'short' : n <= 4 ? 'medium' : 'long') :
                                (n <= 15 ? 'short' : n <= 30 ? 'medium' : 'long');
    }
    function selectOptions(id, all, pairs) {
        const el = $(id), current = el.value;
        el.replaceChildren(new Option(all, ''), ...pairs.map(([value, name]) => new Option(name, value)));
        el.value = pairs.some(([value]) => value === current) ? current : '';
    }
    function refreshOptions() {
        const items = [...active.items.values()];
        const groups = [...new Set(items.flatMap(categories))].sort((a, b) => String(a).localeCompare(String(b)));
        selectOptions('browseCategory', 'All categories', groups.map(x => [String(x), String(x)]));
        const difficulties = new Set(items.map(level));
        selectOptions('browseDifficulty', 'All levels', [...Object.values(levels), 'Other']
            .filter(x => difficulties.has(x)).map(x => [x, x]));
        $('inactiveFilter').hidden = !items.some(x => x.inactive);
    }
    function switchTab(index) {
        if (expired || active === sources[index]) return;
        if (active) for (const field of fields)
            active.filters[field.id] = field.type === 'checkbox' ? field.checked : field.value;
        active = sources[index];
        tabs.forEach((el, i) => {
            el.setAttribute('aria-selected', String(i === index));
            el.tabIndex = i === index ? 0 : -1;
        });
        $('catalogPanel').setAttribute('aria-labelledby', tabs[index].id);
        $('browseResults').setAttribute('aria-label', 'Speediance ' + active.label);
        $('searchLabel').textContent = 'Search ' + active.label;
        $('lengthLabel').textContent = active.program ? 'Program length' : 'Duration';
        selectOptions('browseLength', 'Any length', active.program ?
            [['short','1–2 weeks'], ['medium','3–4 weeks'], ['long','5+ weeks']] :
            [['short','Up to 15 min'], ['medium','16–30 min'], ['long','31+ min']]);
        refreshOptions();
        for (const field of fields) {
            if (field.type === 'checkbox') field.checked = active.filters[field.id] ?? field.defaultChecked;
            else field.value = active.filters[field.id] || '';
        }
        render();
        if (!active.error) loadPages(active);
    }
    async function loadPages(source) {
        if (!source.more || source.loading || expired) return;
        source.loading = true;
        source.error = false;
        render();
        try {
            while (source.more && source === active && !expired) {
                const value = await request('browse/' + source.path + '?page=' + source.page);
                if (expired) return;
                const rows = value[source.path];
                if (!Array.isArray(rows) || value.page !== source.page || typeof value.hasMore !== 'boolean')
                    throw new Error('Unexpected catalog format');
                const count = source.items.size;
                for (const item of rows) if (item.id && !source.items.has(item.id))
                    source.items.set(item.id, item);
                source.page += 1;
                source.more = value.hasMore && source.items.size > count;
                if (active === source) { refreshOptions(); render(); }
            }
        } catch {
            source.error = true;
        } finally {
            source.loading = false;
            if (active === source && !expired) render();
        }
    }

    function facts(item, extra = [], includeTime = true) {
        const row = node('span', null, 'catalog-facts');
        if (includeTime && item.durationMinute > 0) row.append(node('b', item.durationMinute + ' min'));
        if (includeTime && item.weekCount > 0) row.append(node('b', item.weekCount + (item.weekCount == 1 ? ' week' : ' weeks')));
        if (item.weekTrainingFrequency > 0) row.append(node('span', item.weekTrainingFrequency + '× a week'));
        for (const text of [levels[item.difficultyId], machines[item.deviceType], ...extra])
            if (text) row.append(node('span', text));
        return row;
    }
    function image(url, fallback, onError) {
        if (!url) return fallback;
        const img = node('img');
        img.alt = '';
        img.loading = 'lazy';
        img.referrerPolicy = 'no-referrer';
        img.addEventListener('error', () => {
            if (fallback) img.replaceWith(fallback);
            else img.remove();
            onError?.();
        }, {once: true});
        img.src = url;
        return img;
    }
    function card(item, isProgram) {
        const el = button(null, () => openDetail(item, isProgram), 'catalog-row');
        el.setAttribute('aria-haspopup', 'dialog');
        const length = isProgram ? item.weekCount : item.durationMinute;
        const fallback = node('span', null, 'catalog-duration' + (isProgram ? ' weeks' : ''));
        if (length > 0) fallback.append(node('strong', length), isProgram ? (length == 1 ? 'week' : 'weeks') : 'min');
        else fallback.textContent = isProgram ? 'Program' : 'Workout';
        const url = item.coverImg || item.courseImg || item.appShortBackgroundImage;
        const copy = node('span', null, 'catalog-copy');
        const summary = facts(item, [], Boolean(url));
        copy.append(node('strong', title(item), 'catalog-name'), summary);
        const topics = [...new Set([...categories(item), ...names(item.tagList)])];
        if (topics.length) copy.append(node('span', topics.join(', '), 'catalog-tags'));
        if (item.inactive) copy.append(node('span', 'Inactive', 'catalog-state warn'));
        if (yes(item.isMyFavorites)) copy.append(node('span', 'Favorite', 'catalog-state'));
        if (yes(item.isNew)) copy.append(node('span', 'New', 'catalog-state'));
        else if (yes(item.isHot)) copy.append(node('span', 'Popular', 'catalog-state'));
        el.append(image(url, fallback, () => summary.querySelector('b')?.remove()), copy);
        const li = node('li');
        li.append(el);
        return li;
    }
    function render() {
        if (expired) return;
        const s = active, terms = normalized($('browseSearch').value).trim().split(/\s+/).filter(Boolean);
        const category = $('browseCategory').value, difficulty = $('browseDifficulty').value, length = $('browseLength').value;
        const mine = $('browseEquipment').checked && equipment, favorite = $('browseFavorites').checked;
        const showInactive = $('browseInactive').checked;
        let hidden = 0, inactive = 0;
        const matches = [...s.items.values()].filter(item => {
            if (item.inactive && !showInactive) { inactive++; return false; }
            if (mine && !matchesEquipment(item)) { hidden++; return false; }
            if ((favorite && !yes(item.isMyFavorites)) || (difficulty && level(item) !== difficulty) ||
                (length && lengthGroup(item) !== length) || (category && !categories(item).includes(category))) return false;
            if (!terms.length) return true;
            const words = normalized([title(item), item.description, level(item), machines[item.deviceType],
                                      ...categories(item), ...names(item.tagList)].join(' '));
            return terms.every(term => words.includes(term));
        });
        const notice = $('browseNotice'), grid = $('browseResults');
        notice.replaceChildren();
        if (s.error) {
            notice.append(node('p', s.items.size ? 'Some results did not load. You can still browse the items below.' :
                'Could not load ' + s.label + ' from Speediance.', 'error'), button('Retry', () => loadPages(s)));
        } else if (!s.more && !matches.length && !s.items.size) {
            notice.append(node('p', 'Speediance returned no ' + s.label + '.'),
                button('Refresh', () => { s.page = 1; s.more = true; loadPages(s); }));
        } else if (!s.more && !matches.length) {
            notice.append(node('p', 'No matches. Try a different search or change the filters.'));
        }
        const counts = [];
        if (matches.length || !s.more) counts.push(matches.length.toLocaleString() + ' ' +
            (matches.length === 1 ? s.label.slice(0, -1) : s.label));
        if (hidden) counts.push(hidden + ' hidden by equipment');
        if (inactive) counts.push(inactive + ' inactive');
        if (s.more && !s.error) counts.push('Loading ' + (s.items.size ? 'more ' : '') + s.label + '…');
        $('browseCount').textContent = counts.join(' · ');
        $('browseReset').hidden = !(terms.length || category || difficulty || length || favorite || showInactive || (equipment && !mine));
        // Reuse visible rows when a new page arrives. Keyboard focus and image
        // loads should not reset while the person is exploring the first page.
        const visible = matches.slice(0, s.limit).map(item => {
            if (!item.element) item.element = card(item, s.program);
            return item.element;
        });
        let same = 0;
        while (same < visible.length && grid.children[same] === visible[same]) same++;
        while (grid.children.length > same) grid.lastElementChild.remove();
        grid.append(...visible.slice(same));
        $('browseMore').hidden = matches.length <= s.limit;
        const next = Math.min(40, matches.length - s.limit);
        if (next > 0) $('browseMore').textContent = 'Show ' + next + ' more ' + (next === 1 ? s.label.slice(0, -1) : s.label);
    }

    function mass(kg) {
        if (!(Number(kg) > 0)) return '';
        const value = pounds ? Number(kg) * 2.2046226218 : Number(kg);
        return value.toLocaleString(undefined, {maximumFractionDigits: 1}) + (pounds ? ' lb' : ' kg');
    }
    function goal(ex) {
        const sets = String(ex.setsAndReps || '').split(',').map(v => v.trim()).filter(Boolean);
        const method = Number(ex.completionMethod);
        if (method === 4) return ex.burningTimes > 0 ? ex.burningTimes + ' sec follow-along' : 'Follow-along';
        if (!sets.length) return '';
        const unit = method === 5 ? 'kcal' : method === 2 || (method === 0 && String(ex.selectCompletionMethod) === '1')
            ? 'sec' : method === 1 ? 'reps' : '';
        const allEqual = new Set(sets).size === 1;
        return (allEqual && sets.length > 1 ? sets.length + ' × ' + sets[0] : sets.join(', ')) + (unit ? ' ' + unit : '');
    }
    function showWorkout(item, body) {
        const stats = [];
        if (item.estimatedCalorie > 0) stats.push(item.estimatedCalorie + ' kcal estimated');
        if (item.estimatedCapacity > 0) stats.push(mass(item.estimatedCapacity) + ' volume');
        body.append(facts(item, stats));
        if (item.courseContext) body.append(node('p', item.courseContext));
        if (equipment && !matchesEquipment(item)) body.append(node('p', 'This workout uses equipment outside your selection in Settings.'));
        const rows = list(item.actionLibraryList);
        if (rows.length) body.append(node('h3', 'Exercises'));
        else body.append(node('p', 'Speediance did not list individual exercises for this workout.'));
        for (const ex of rows) {
            const row = node('div', null, 'catalog-set');
            if (ex.restricted) row.textContent = 'Check exercise access in the Speediance app.';
            else {
                const img = image(ex.img, null);
                if (img) row.append(img);
                const copy = node('span');
                const weight = Number(ex.dataStatType) === 6 ? '' : mass(ex.recommendedWeight);
                copy.append(node('strong', ex.title || 'Exercise'), [
                    goal(ex), weight ? weight + ' suggested' : '', ex.mainMuscleGroupName || names(ex.mainMuscleGroupList).join(', ')
                ].filter(Boolean).join(' · '));
                row.append(copy);
            }
            body.append(row);
        }
        $('schedulePanel').hidden = false;
    }
    function showProgram(item, body) {
        body.append(facts(item));
        if (item.description) body.append(node('p', item.description));
        body.append(node('p', 'Open a workout to schedule it individually. Start the full program in the Speediance app.'));
        const weeks = list(item.exclusivePlanWeekList);
        if (!weeks.length) body.append(node('p', 'Speediance did not include the weekly plan.'));
        weeks.forEach((week, i) => {
            const group = node('details');
            group.open = !i;
            group.append(node('summary', 'Week ' + (week.week ?? i + 1)));
            list(week.exclusivePlanDayList).forEach((day, j) => {
                const courses = list(day.courseList);
                for (const entry of courses.length ? courses : [null]) {
                    const available = entry?.id && title(entry);
                    const row = available ? button(null, () => openDetail(entry, false), 'catalog-day') :
                                            node('div', null, 'catalog-day');
                    const copy = node('span');
                    if (available) {
                        row.setAttribute('aria-haspopup', 'dialog');
                        copy.append(node('strong', title(entry)), facts(entry));
                    } else copy.textContent = entry ? 'Workout unavailable' : 'Rest day';
                    row.append(node('span', 'Day ' + (day.day ?? j + 1)), copy);
                    group.append(row);
                }
            });
            body.append(group);
        });
    }

    function resetSchedule() {
        $('schedulePanel').hidden = true;
        $('scheduleBtn').hidden = false;
        $('schedulePicker').hidden = true;
        $('scheduleDate').value = '';
        $('scheduleConfirm').disabled = true;
        $('scheduleResult').textContent = '';
        $('scheduleResult').className = '';
        $('closeCourse').textContent = program.open ? 'Back to program' : 'Close';
    }
    async function openDetail(item, isProgram) {
        const dialog = isProgram ? program : course;
        const heading = $(isProgram ? 'programModalTitle' : 'courseModalTitle');
        const body = $(isProgram ? 'programBody' : 'courseBody');
        details.get(dialog)?.controller.abort();
        const current = {controller: new AbortController()};
        details.set(dialog, current);
        if (!isProgram) resetSchedule();
        heading.textContent = title(item);
        const loading = node('p', 'Loading details…');
        loading.setAttribute('role', 'status');
        body.replaceChildren(loading);
        if (!dialog.open) dialog.showModal();
        else $(isProgram ? 'closeProgram' : 'closeCourse').focus();
        dialog.scrollTop = 0;
        const showing = () => !expired && dialog.open && details.get(dialog) === current;
        try {
            const value = await request('browse/' + (isProgram ? 'program/' : 'course/') + encodeURIComponent(item.id),
                                        {signal: current.controller.signal});
            if (!showing()) return;
            if (value.id !== item.id || !(isProgram ? value.name : value.courseTitle)) throw new Error('Incomplete item');
            heading.textContent = title(value);
            body.replaceChildren();
            if (isProgram) showProgram(value, body);
            else showWorkout(value, body);
            current.value = value;
        } catch (error) {
            if (!showing()) return;
            const removed = error.status === 410, locked = error.status === 403;
            body.replaceChildren(node('p', removed ? 'Speediance has removed this item. Choose another one.' :
                locked ? 'Open the Speediance app to check your access to this item.' :
                'Could not load these details. Check your connection and try again.'));
            body.firstChild.setAttribute('role', 'alert');
            if (!removed) body.append(button('Retry', () => openDetail(item, isProgram)));
        }
    }
    function localDate() {
        const now = new Date();
        return [now.getFullYear(), String(now.getMonth() + 1).padStart(2, '0'), String(now.getDate()).padStart(2, '0')].join('-');
    }
    function previewSchedule() {
        const input = $('scheduleDate'), item = details.get(course)?.value;
        input.min = localDate();
        $('scheduleConfirm').disabled = !input.validity.valid || !item || saving;
        $('scheduleResult').textContent = $('scheduleConfirm').disabled ? '' : 'Add “' + item.courseTitle + '” on ' + input.value + '?';
    }
    async function confirmSchedule() {
        const current = details.get(course), item = current?.value, input = $('scheduleDate');
        if (saving || expired || !item || !course.open || $('schedulePicker').hidden) return;
        input.min = localDate();
        if (!input.reportValidity()) return;
        const date = input.value, result = $('scheduleResult');
        saving = true;
        $('schedulePicker').hidden = true;
        $('closeCourse').disabled = true;
        result.textContent = 'Adding the workout to your Speediance calendar…';
        try {
            const receipt = await request('schedule_course', {
                method: 'POST', headers: {'Content-Type': 'application/json'},
                body: JSON.stringify({date, courseId: item.id, title: item.courseTitle, status: 1})
            });
            if (receipt.success !== true) throw new Error('Unconfirmed calendar change');
            result.replaceChildren(receipt.already ? 'Already scheduled for ' + date + '. ' : 'Scheduled for ' + date + '. ',
                                   link('View calendar', '/?date=' + encodeURIComponent(date) + '#training-calendar'));
        } catch (error) {
            if (expired) return;
            result.className = 'error';
            result.textContent = ({
                400: 'Check the date. Reopen the workout and choose today or a future day.',
                403: 'Check your access in the Speediance app before scheduling.',
                409: 'Your account or the workout changed. Reload and review the workout before scheduling.',
                410: 'Speediance has removed this workout. Choose another one.'
            })[error.status] || 'The change could not be confirmed. Check your Speediance calendar before trying again.';
        } finally {
            saving = false;
            $('closeCourse').disabled = false;
            if (course.open) {
                $('closeCourse').focus({preventScroll: true});
                result.scrollIntoView({block: 'nearest'});
            }
        }
    }

    tabs.forEach((tab, index) => {
        tab.addEventListener('click', () => switchTab(index));
        tab.addEventListener('keydown', event => {
            const target = {ArrowLeft: 1 - index, ArrowRight: 1 - index, Home: 0, End: 1}[event.key];
            if (typeof target !== 'number') return;
            event.preventDefault();
            switchTab(target);
            tabs[target].focus();
        });
    });
    $('equipmentFilter').hidden = !equipment;
    for (const field of fields) field.addEventListener('input', () => { active.limit = 40; render(); });
    $('browseReset').addEventListener('click', () => {
        for (const field of fields) {
            if (field.type === 'checkbox') field.checked = field.defaultChecked;
            else field.value = '';
        }
        active.limit = 40;
        render();
        $('browseSearch').focus();
    });
    $('browseMore').addEventListener('click', () => {
        const previous = active.limit;
        active.limit += 40;
        render();
        $('browseResults').children[previous]?.querySelector('button').focus();
    });
    for (const dialog of [course, program]) {
        dialog.addEventListener('cancel', e => { if (saving) e.preventDefault(); });
        dialog.addEventListener('close', () => {
            if (dialog.open) return;
            details.get(dialog)?.controller.abort();
            details.delete(dialog);
        });
    }
    $('closeCourse').addEventListener('click', () => course.close());
    $('closeProgram').addEventListener('click', () => program.close());
    $('scheduleBtn').addEventListener('click', () => {
        $('scheduleBtn').hidden = true;
        $('schedulePicker').hidden = false;
        previewSchedule();
        $('scheduleDate').focus();
    });
    $('scheduleDate').addEventListener('input', previewSchedule);
    $('cancelSchedule').addEventListener('click', () => {
        resetSchedule();
        $('schedulePanel').hidden = false;
        $('scheduleBtn').focus();
    });
    $('scheduleConfirm').addEventListener('click', confirmSchedule);
    switchTab(0);
})();
