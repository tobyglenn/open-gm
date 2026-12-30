/* Uses the same account, set format and calendar endpoint as the native clients. */
(() => {
    'use strict';
    const $ = id => document.getElementById(id);
    const cards = [...document.querySelectorAll('.workout-card')];
    const names = new Map(cards.map(c => [c.dataset.code, c.dataset.name]));
    const checked = () => cards.filter(c => c.querySelector('input').checked);
    let selecting = false, exporting = false;
    function say(id, text, error = false) {
        $(id).textContent = text;
        $(id).classList.toggle('is-error', error);
    }
    function updateSelection() {
        const visible = cards.filter(c => !c.hidden);
        const count = checked().length;
        const visibleCount = visible.filter(c => c.querySelector('input').checked).length;
        $('selectVisible').checked = visibleCount > 0 && visibleCount === visible.length;
        $('selectVisible').indeterminate = visibleCount > 0 && visibleCount < visible.length;
        $('selectVisible').disabled = !visible.length || exporting;
        $('exportSelectedBtn').disabled = !count || exporting;
        $('selectModeBtn').disabled = exporting;
        if (!exporting) $('exportSelectedBtn').textContent = `Export selected (${count})`;
        const searching = $('workoutSearch').value.trim();
        $('workoutCount').textContent = !searching ? '' : visible.length
            ? `${visible.length} of ${cards.length} workouts` : 'No workouts found. Try another name.';
    }
    function setSelecting(on) {
        selecting = on;
        $('selectionActions').hidden = !on;
        $('selectModeBtn').textContent = on ? 'Cancel' : 'Select';
        $('selectModeBtn').setAttribute('aria-pressed', String(on));
        for (const card of cards) {
            const checkbox = card.querySelector('input');
            card.draggable = !on;
            checkbox.hidden = !on;
            card.classList.toggle('selecting', on);
            if (!on) checkbox.checked = false;
        }
        updateSelection();
    }
    $('workoutSearch')?.addEventListener('input', e => {
        const words = e.target.value.toLocaleLowerCase().trim().split(/\s+/);
        for (const c of cards) c.hidden = !words.every(word => c.dataset.name.toLocaleLowerCase().includes(word));
        updateSelection();
    });
    $('selectModeBtn')?.addEventListener('click', () => setSelecting(!selecting));
    $('selectVisible')?.addEventListener('change', e => {
        for (const c of cards) if (!c.hidden) c.querySelector('input').checked = e.target.checked;
        updateSelection();
    });
    $('workout-grid').addEventListener('change', updateSelection);

    const preview = $('workoutPreview');
    let previewRequest = 0;
    function describeSets(exercise, unit) {
        const sets = exercise.sets || [];
        const goals = sets.map(set => {
            const target = set.reps + (set.unit === 'sec' ? ' sec' : set.reps === 1 ? ' rep' : ' reps');
            if (!(set.weight > 0)) return target;
            const load = exercise.level ? 'Level ' + set.weight
                : exercise.preset_id >= 0 ? set.weight + ' RM' : set.weight + ' ' + unit;
            return target + ' · ' + load;
        });
        if (goals.length <= 1) return goals[0] || '';
        return goals.every(g => g === goals[0]) ? goals.length + ' × ' + goals[0] : goals.join('  /  ');
    }

    async function showWorkout(code, name) {
        const request = ++previewRequest;
        const list = $('previewExercises');
        const retry = $('retryPreview');
        $('previewTitle').textContent = name;
        $('previewEdit').href = window.BASE + '/edit/' + encodeURIComponent(code);
        list.replaceChildren();
        retry.hidden = true;
        say('previewStatus', 'Loading exercises…');
        if (!preview.open) preview.showModal();
        else preview.querySelector('[data-dismiss]').focus();
        try {
            const {exercises, unit} = await api('/workouts/' + encodeURIComponent(code));
            if (!preview.open || request !== previewRequest) return;
            if (!Array.isArray(exercises)) throw new Error('Could not read the exercise list.');
            const rows = exercises.map(exercise => {
                const row = document.createElement('li');
                row.textContent = exercise.name || 'Exercise';
                const summary = describeSets(exercise, unit);
                if (summary) {
                    const sets = document.createElement('p');
                    sets.textContent = summary;
                    row.append(sets);
                }
                return row;
            });
            list.replaceChildren(...rows);
            list.scrollTop = 0;
            say('previewStatus', rows.length ? rows.length + (rows.length === 1 ? ' exercise' : ' exercises')
                : 'No exercises listed for this workout.');
        } catch (error) {
            if (!preview.open || request !== previewRequest) return;
            say('previewStatus', error.message, true);
            retry.hidden = false;
            retry.onclick = () => showWorkout(code, name);
        }
    }

    async function download(items, progress) {
        // A large collection must not issue fifty simultaneous vendor requests.
        const plans = [];
        for (const [i, card] of items.entries()) {
            progress.textContent = `Preparing ${i + 1} of ${items.length}…`;
            const { name, unit, exercises } = await api('/workouts/' + encodeURIComponent(card.dataset.code));
            if (!Array.isArray(exercises) || !exercises.length) throw new Error(`Could not read all exercises for ${name}. No file was created.`);
            plans.push({name, unit, exercises});
        }
        const a = document.createElement('a');
        a.download = `OpenGM-workouts-${localDate(new Date())}.json`;
        a.href = URL.createObjectURL(new Blob([JSON.stringify(plans, null, 2)], {type:'application/json'}));
        document.body.appendChild(a);
        a.click();
        a.remove();
        setTimeout(() => URL.revokeObjectURL(a.href), 30000);
    }
    $('exportSelectedBtn')?.addEventListener('click', async () => {
        const selected = checked();
        if (exporting || !selected.length) return;
        exporting = true;
        updateSelection();
        try {
            await download(selected, $('exportSelectedBtn'));
            setSelecting(false);
            say('homeStatus', `Exported ${selected.length} ${selected.length === 1 ? 'workout' : 'workouts'}.`);
        } catch (error) { say('homeStatus', error.message, true); }
        finally { exporting = false; updateSelection(); }
    });

    let chosen;
    const options = $('workoutDialog');
    function more(card) {
        chosen = card;
        const code = encodeURIComponent(card.dataset.code);
        $('optionsTitle').textContent = card.dataset.name;
        $('editLink').href = window.BASE + '/edit/' + code;
        $('shareLink').href = window.BASE + '/gm-hub?workout=' + code + '#community';
        $('archiveWorkout').disabled = Boolean(card.dataset.archived);
        $('archiveWorkout').textContent = card.dataset.archived ? 'Copy saved in the archive' : 'Save a copy in the archive';
        say('optionsStatus', '');
        options.showModal();
    }
    let working = false;
    async function action(fn) {
        if (working) return;
        working = true;
        for (const b of options.querySelectorAll('button')) b.disabled = true;
        try { await fn(chosen); }
        catch (error) { say('optionsStatus', error.message, true); }
        finally {
            working = false;
            for (const b of options.querySelectorAll('button')) b.disabled = false;
            $('archiveWorkout').disabled = Boolean(chosen.dataset.archived);
        }
    }
    $('archiveWorkout').onclick = () => action(async card => {
        await api('/workouts/archive/from-speediance', {body: {code: card.dataset.code}});
        card.dataset.archived = 'yes';
        $('archiveWorkout').textContent = 'Copy saved in the archive';
        say('optionsStatus', 'Your original is still on Speediance.');
    });
    $('exportWorkout').onclick = () => action(async card => {
        await download([card], $('optionsStatus'));
        say('optionsStatus', 'Exported one workout.');
    });
    $('deleteWorkout').onclick = () => action(async card => {
        if (!confirm(`Permanently delete “${card.dataset.name}” from your Speediance account?`)) return;
        await api('/workouts/' + encodeURIComponent(card.dataset.id), {method: 'DELETE'});
        location.reload();
    });
    for (const button of document.querySelectorAll('[data-dismiss]')) button.onclick = () => button.closest('dialog').close();
    options.addEventListener('cancel', e => { if (working) e.preventDefault(); });

    let dragging = null;
    function enableDrag(element, item) {
        element.draggable = true;
        element.ondragstart = e => {
            if (selecting || pending) { e.preventDefault(); return; }
            dragging = item;
            e.dataTransfer.effectAllowed = item.from_date ? 'move' : 'copy';
            e.dataTransfer.setData('text/plain', item.name);
        };
        element.ondragend = () => { dragging = null; };
    }
    for (const card of cards) {
        const {code, name} = card.dataset;
        for (const image of card.querySelectorAll('img')) {
            image.draggable = false;
            image.onerror = () => image.remove();
            if (image.complete && !image.naturalWidth) image.remove();
        }
        enableDrag(card, {code, name});
        card.addEventListener('click', e => {
            if (selecting) {
                if (!e.target.matches('input')) {
                    e.preventDefault();
                    if (!exporting) card.querySelector('input').click();
                }
                return;
            }
            const op = e.target.closest('button')?.dataset.action;
            if (op === 'schedule') beginBooking(code);
            else if (op === 'options') more(card);
            else showWorkout(code, name);
        });
    }

    // Civil dates never go through UTC. Pin navigation to day one, even on the 31st.
    const pad = n => String(n).padStart(2, '0');
    const localDate = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    const today = () => localDate(new Date());
    const civil = day => { const [y,m,d] = day.split('-').map(Number); return new Date(y,m-1,d,12); };
    const fullDate = day => civil(day).toLocaleDateString(undefined, {weekday:'long', month:'long', day:'numeric'});
    // The course browser links back to the exact day that was booked.
    const requested = new URLSearchParams(location.search).get('date') || '';
    let selected = /^(?:19|20|21)\d{2}-\d{2}-\d{2}$/.test(requested) && localDate(civil(requested)) === requested
        ? requested : today();
    let current = civil(selected.slice(0, 7) + '-01');
    let first = 1;
    try { first = localStorage.getItem('firstDayOfWeek') === '0' ? 0 : 1; } catch {}
    let month, monthRequest = 0, dayRequest = 0, pending = false, source = null;
    const booking = $('bookingDialog');
    const status = {done:'Completed', different:'Other training recorded', missed:'Missed', planned:'Planned'};
    const editable = (p, day) => p.yours && p.code && day >= today() && p.status !== 'done' && names.has(String(p.code));
    const button = (text, fn, label) => {
        const b = document.createElement('button');
        b.type = 'button';
        b.textContent = text;
        b.onclick = fn;
        if (label) b.setAttribute('aria-label', label);
        return b;
    };

    function beginBooking(code, from_date, day) {
        if (pending) return;
        if (!cards.length) { location.href = window.BASE + '/create'; return; }
        source = from_date || null;
        $('bookingTitle').textContent = source ? 'Move workout' : 'Schedule workout';
        $('confirmBooking').textContent = source ? 'Move workout' : 'Schedule';
        $('bookingWorkout').value = code || cards[0].dataset.code;
        $('bookingWorkout').disabled = Boolean(source);
        $('bookingDate').min = today();
        $('bookingDate').value = day || (selected >= today() ? selected : today());
        say('bookingError', '');
        booking.showModal();
    }
    booking.addEventListener('cancel', e => { if (pending) e.preventDefault(); });
    $('bookingForm').onsubmit = e => {
        e.preventDefault();
        const date = $('bookingDate').value;
        if (source === date) { say('bookingError', 'Choose a different day.', true); return; }
        saveBooking({code:$('bookingWorkout').value, date, scheduled:true, ...(source ? {from_date:source} : {})});
    };
    async function saveBooking(body) {
        if (pending) return;
        pending = true;
        for (const b of booking.querySelectorAll('button')) b.disabled = true;
        say('calendarStatus', 'Updating calendar…');
        try {
            const result = await api('/calendar', {body});
            if (booking.open) booking.close();
            selected = body.date;
            current = civil(selected.slice(0,7) + '-01');
            await refreshMonth();
            const verb = result.already ? 'Already scheduled' : body.from_date ? 'Moved' : body.scheduled ? 'Scheduled' : 'Removed';
            const text = `${verb} · ${names.get(body.code)} · ${fullDate(body.date)}`;
            say('calendarStatus', text);
            say('homeStatus', text);
        } catch (error) {
            say('calendarStatus', error.message, true);
            if (booking.open) say('bookingError', error.message, true);
            await refreshMonth();
        } finally {
            pending = false;
            for (const b of booking.querySelectorAll('button')) b.disabled = false;
        }
    }

    function navigate(date) {
        selected = date;
        current = civil(date.slice(0,7) + '-01');
        say('calendarStatus', '');
        refreshMonth();
    }
    $('prevMonth').onclick = () => navigate(localDate(new Date(current.getFullYear(), current.getMonth() - 1, 1)));
    $('nextMonth').onclick = () => navigate(localDate(new Date(current.getFullYear(), current.getMonth() + 1, 1)));
    $('todayButton').onclick = () => navigate(today());
    $('toggleFirstDay').onclick = () => {
        first = 1 - first;
        try { localStorage.setItem('firstDayOfWeek', String(first)); } catch {}
        if (month) renderGrid();
    };
    $('planHere').onclick = () => beginBooking(null, null, selected);

    async function refreshMonth() {
        const request = ++monthRequest;
        ++dayRequest;
        const ym = localDate(current).slice(0,7);
        month = null;
        $('currentMonthLabel').textContent = current.toLocaleDateString(undefined, {year:'numeric', month:'long'});
        $('calendarGrid').replaceChildren();
        $('weekdayHeaders').replaceChildren();
        $('dayCompare').hidden = true;
        $('monthSummary').textContent = 'Loading calendar…';
        try {
            const data = await api('/calendar?month=' + ym);
            if (request !== monthRequest) return;
            month = data;
            renderGrid();
            showDay(selected);
        } catch (error) {
            if (request !== monthRequest) return;
            $('monthSummary').textContent = error.message + ' ';
            $('monthSummary').append(button('Retry', refreshMonth));
        }
    }

    function renderGrid() {
        const grid = $('calendarGrid');
        const headers = $('weekdayHeaders');
        grid.replaceChildren();
        headers.replaceChildren();
        const weekday = ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];
        for (let i=0; i<7; ++i) {
            const span = document.createElement('span');
            span.textContent = weekday[(i + first) % 7];
            headers.append(span);
        }
        $('toggleFirstDay').textContent = first ? 'Mon first' : 'Sun first';
        const count = new Date(current.getFullYear(), current.getMonth()+1, 0).getDate();
        const offset = (current.getDay() - first + 7) % 7;
        let completed = 0, ahead = 0, missed = 0;
        for (let i=1; i<=count; ++i) {
            const day = month.month + '-' + pad(i);
            const {planned, done} = month.days[day] || {planned:[], done:[]};
            const upcoming = planned.filter(p => p.status === 'planned');
            const absent = planned.filter(p => p.status === 'missed');
            const info = [fullDate(day), ...planned.map(p => `${p.title} (${status[p.status]})`), ...done.map(d => `${d.title} (completed)`)];
            completed += done.length;
            ahead += upcoming.length;
            missed += absent.length;
            const cell = button(String(i), () => showDay(day), info.join(', '));
            cell.dataset.date = day;
            cell.className = 'calendar-day';
            cell.title = info.join('\n');
            cell.setAttribute('aria-pressed', String(day === selected));
            if (day === today()) cell.setAttribute('aria-current','date');
            if (i === 1) cell.style.gridColumnStart = String(offset+1);
            const marks = document.createElement('span');
            for (const [kind, number] of [['planned',upcoming.length],['done',done.length],['missed',absent.length]]) {
                if (number) { const dot = document.createElement('i'); dot.className = kind; marks.append(dot); }
            }
            cell.append(marks);
            cell.ondragover = e => {
                if (!dragging || day < today()) return;
                e.preventDefault();
                cell.classList.add('drag-over');
            };
            cell.ondragleave = () => cell.classList.remove('drag-over');
            cell.ondrop = e => {
                e.preventDefault();
                cell.classList.remove('drag-over');
                const item = dragging;
                dragging = null;
                if (item && day >= today() && item.from_date !== day) saveBooking({code:item.code, date:day, scheduled:true, from_date:item.from_date});
            };
            grid.append(cell);
        }
        $('monthSummary').textContent = `${completed} completed · ${ahead} planned · ${missed} missed`;
    }

    function showDay(day) {
        selected = day;
        const request = ++dayRequest;
        for (const cell of $('calendarGrid').children) cell.setAttribute('aria-pressed', String(day === cell.dataset.date));
        $('dayCompareTitle').textContent = fullDate(day);
        const plannedBox = $('dayPlanned'), doneBox = $('dayDone');
        plannedBox.replaceChildren();
        doneBox.replaceChildren();
        const {planned,done} = month.days[day] || {planned:[],done:[]};
        for (const plan of planned) {
            const row = document.createElement('div');
            row.className = 'agenda-row';
            const code = String(plan.code);
            if (plan.code && names.has(code)) {
                const title = button(plan.title, () => showWorkout(code, plan.title), 'View exercises for ' + plan.title);
                title.className = 'workout-title';
                title.setAttribute('aria-haspopup', 'dialog');
                row.append(title);
            } else {
                const title = document.createElement('strong');
                title.textContent = plan.title;
                row.append(title);
            }
            const state = document.createElement('p');
            state.textContent = (status[plan.status] || 'Planned') + (!plan.yours ? ' · Program' : '');
            row.append(state);
            if (editable(plan, day)) {
                enableDrag(row, {code, name:plan.title, from_date:day});
                row.append(button('Move', () => beginBooking(code,day,day), 'Move ' + plan.title));
                row.append(button('Remove', () => {
                    if (confirm(`Remove “${plan.title}” from ${fullDate(day)}?`)) saveBooking({date:day,code,scheduled:false});
                }, 'Remove ' + plan.title));
            }
            plannedBox.append(row);
        }
        if (!planned.length && !done.length) plannedBox.textContent = day >= today() ? 'No workouts scheduled.' : 'No training recorded.';
        for (const session of done) {
            const row = document.createElement('div');
            row.className = 'agenda-row completed';
            const details = [session.duration_min && Math.round(session.duration_min)+' min', session.volume && Math.round(session.volume).toLocaleString()+' '+month.unit,
                session.calories && Math.round(session.calories)+' kcal'].filter(Boolean);
            row.innerHTML = `<strong>${esc(session.title)}</strong><p>${esc(['Completed', ...details].join(' · '))}</p>`;
            doneBox.append(row);
            if (session.source !== 'speediance' || !session.id) continue;
            const sets = document.createElement('div');
            const expand = button('View sets', async () => {
                if (sets.childElementCount) {
                    sets.hidden = !sets.hidden;
                    expand.textContent = sets.hidden ? 'View sets' : 'Hide sets';
                    expand.setAttribute('aria-expanded', String(!sets.hidden));
                    return;
                }
                expand.disabled = true;
                try {
                    const training = await api('/history/sessions/' + encodeURIComponent(session.id));
                    if (dayRequest !== request) return;
                    sets.innerHTML = training.exercises.map(ex => `<p>${esc(ex.name)} · ${esc(ex.sets.map(s => s.reps ? `${s.reps} × ${s.weight} ${month.unit}` : `${s.seconds} s`).join(', '))}</p>`).join('') || '<p>No set details recorded.</p>';
                    expand.textContent = 'Hide sets';
                    expand.setAttribute('aria-expanded','true');
                } catch (error) { sets.textContent = error.message; }
                finally { expand.disabled = false; }
            });
            expand.setAttribute('aria-expanded', 'false');
            row.append(expand, sets);
        }
        $('planHere').hidden = day < today();
        $('planHere').textContent = cards.length ? 'Schedule a workout' : 'Create a workout';
        $('dayCompare').hidden = false;
    }
    refreshMonth();
})();
