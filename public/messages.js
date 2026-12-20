import { make } from './list-ui.js';

const el = key => document.getElementById('msg-' + key);
const note = (text, bad = false) => {
  el('status').textContent = text;
  el('status').classList.toggle('error', bad);
};

export function messageFilters(fields) {
  const query = fields.query.trim();
  let person = fields.person.trim();
  const body = { action: 'search', order: fields.order, timeZone: fields.timeZone };
  if (query) Object.assign(body, { query, mode: fields.mode });
  if (person) {
    // Normalize explicit international numbers only. Never guess a region.
    if (fields.by === 'address' && /^\+[\d ().-]+$/.test(person)) person = person.replace(/[ ().-]/g, '');
    body.participant = { by: fields.by, value: person };
  }
  for (const k of ['from', 'to', 'channel', 'direction']) if (fields[k]) body[k] = fields[k];
  if (fields.attachment) body.hasAttachment = fields.attachment === 'yes';
  if (Object.keys(body).length === 3) throw new Error('Enter text, a person or at least one filter.');
  if (body.from && body.to && body.from > body.to) throw new Error('Choose an end date on or after the start date.');
  return body;
}

function preview(hit, query) {
  const content = make('span', undefined, 'msg-text');
  if (!hit.preview) {
    content.textContent = 'No plain-text body in this backup.';
    content.classList.add('muted');
    return content;
  }
  // Matching uses the database's normalized copy. Highlight literal spans only.
  const needle = query?.trim();
  const offset = needle ? hit.preview.toLowerCase().indexOf(needle.toLowerCase()) : -1;
  if (offset < 0) content.textContent = hit.preview;
  else content.append(hit.preview.slice(0, offset), make('mark', hit.preview.slice(offset, offset + needle.length)),
    hit.preview.slice(offset + needle.length));
  return content;
}

export function createMessages(api) {
  const form = el('form'), fields = form.elements, dialog = el('source');
  let visit = 0, version = 0, readVersion = 0, revision, next, filters, selected, origin, scrollTop;
  let inThread = [], hasEarlier = false, hasLater = false;
  const call = body => api('messages', body);
  const format = (iso, dateOnly = false) => new Intl.DateTimeFormat(undefined, {
    timeZone: fields.timeZone.value, month: 'short', day: 'numeric', year: 'numeric',
    ...(dateOnly ? {} : { hour: 'numeric', minute: '2-digit', timeZoneName: 'short' }),
  }).format(new Date(iso));
  function describe(row) {
    return [Number(row.count).toLocaleString() + ' messages', format(row.first, true) + ' – ' + format(row.last, true),
      'Attachment content omitted', ...(row.review ? ['Partial coverage · Review needed'] : [])].join(' · ');
  }
  for (const zone of Intl.supportedValuesOf?.('timeZone') || []) {
    if (zone !== 'America/New_York' && zone !== 'UTC') fields.timeZone.add(new Option(zone, zone));
  }
  function hints() {
    el('zone').textContent = 'Dates and times use ' + fields.timeZone.value.replaceAll('_', ' ') + '.';
    const numbers = fields.by.value === 'address';
    el('person-label').textContent = numbers ? 'Number or address' : 'Person or group';
    fields.person.placeholder = numbers ? 'Include the country code' : 'Recorded name';
  }
  function busy(state) {
    el('submit').disabled = state;
    for (const k of ['list','thread','before','after','next']) el(k).inert = state;
    el('list').setAttribute('aria-busy', String(state));
  }
  function closeSource() {
    readVersion++;
    if (dialog.open) dialog.close();
    el('detail').replaceChildren();
  }
  function clearResults() {
    version++;
    closeSource();
    next = revision = filters = selected = origin = null;
    inThread = [];
    el('thread').replaceChildren(); el('list').replaceChildren();
    el('conversation').hidden = el('next').hidden = true;
    el('find').hidden = false;
    busy(false); note('');
  }
  function reset() {
    visit++;
    clearResults();
    form.reset(); hints();
    el('coverage').textContent = '';
    el('extra').open = false;
  }
  async function open() {
    reset();
    const check = visit;
    document.getElementById('messages-title').focus();
    el('coverage').textContent = 'Checking your backup…';
    try {
      const { rows } = await api('message-coverage');
      if (visit !== check) return;
      el('coverage').textContent = rows.length ? rows.map(describe).join(' • ') : 'No message backup has been added.';
    } catch {
      if (visit === check) el('coverage').textContent = 'Backup coverage is unavailable. You can retry your search.';
    }
  }
  function handleError(error) {
    if (error.status === 409 || error.status === 404) {
      clearResults(); el('coverage').textContent = '';
    }
    note(error.message || 'Try your request again.', true);
  }
  async function show(hit) {
    const check = ++readVersion;
    el('detail').replaceChildren(make('p','Loading the original message…','message'));
    dialog.showModal();
    try {
      const data = await call({ action:'read', id:hit.id, revision });
      if (check !== readVersion || !dialog.open) return;
      const { body, subject, participants, citations, locator, attachmentKinds } = data;
      const detail = el('detail');
      detail.replaceChildren(make('p', [format(hit.occurredAt), hit.channel.toUpperCase(), hit.direction].join(' · '), 'meta'));
      if (subject) detail.append(make('h3','Subject'),make('p',subject,'msg-original'));
      detail.append(make('p',body ?? 'No plain-text body in this backup.', 'msg-original'));
      if (hit.hasAttachment) detail.append(make('p','Attachment listed. Content omitted. ' + attachmentKinds.join(', '), 'field-hint'));
      detail.append(make('h3', 'Recorded participants'),make('p','Names come from the backup. Identities are unverified.','field-hint'));
      const people = make('ul');
      for (const p of participants) {
        const identity = p.isSelf ? 'Me' : [p.label,p.address].filter(Boolean).join(' · ') || 'Unknown';
        people.append(make('li', [p.role.toUpperCase(),identity,p.basis.replaceAll('_',' ')].join(' · ')));
      }
      detail.append(people,make('h3','Source location'),make('p',locator,'meta'));
      if (citations.length) {
        const spans = make('details');
        spans.append(make('summary','Text sections and character positions'));
        for (const part of citations) spans.append(make('p',part.locator,'meta'));
        detail.append(spans);
      }
      dialog.scrollTop = 0;
    } catch (error) {
      if (check !== readVersion) return;
      if ([404,409].includes(error.status)) handleError(error);
      else el('detail').replaceChildren(make('p',error.message,'message error'));
    }
  }
  function row(hit, thread = false) {
    const card = make(thread ? 'article' : 'button', undefined, thread ? 'msg-bubble ' + hit.direction : 'msg-hit');
    const header = make('span',undefined,'msg-line');
    const name = make('strong',hit.label);
    const meta = make('span', [hit.direction === 'sent' ? 'Sent' : 'Received', hit.channel.toUpperCase(),
      format(hit.occurredAt)].join(' · '),'msg-time');
    header.append(name,meta);
    card.append(header,preview(hit,filters?.query));
    if (hit.hasAttachment) card.append(make('span', 'Attachment listed. Content omitted.', 'msg-file'));
    if (thread) {
      if (hit.id === selected) {
        card.id='msg-selected'; card.tabIndex=-1;
        card.prepend(make('span','Search match','msg-match'));
      }
      const source = make('button', 'View source', 'secondary');
      source.type='button'; source.addEventListener('click', () => show(hit)); card.append(source);
    } else {
      card.type = 'button';
      card.addEventListener('click', () => {
        origin=card; scrollTop=window.scrollY; selected=hit.id;
        void context('center');
      });
    }
    return card;
  }
  async function search(more=false) {
    if (!more) clearResults();
    const check=++version;
    try {
      filters ??= messageFilters(Object.fromEntries(new FormData(form)));
      note('Searching your messages…'); busy(true);
      const data = await call(more ? { ...filters, after:next } : filters);
      if (version !== check) return;
      revision=data.revision; next=data.next;
      const cards=data.items.map(hit=>row(hit));
      el('list').append(...cards);
      el('next').hidden=!next;
      const count=el('list').childElementCount;
      note(count ? count.toLocaleString() + (count===1?' message shown.':' messages shown.') : 'No matching messages in this backup.');
      if (more) { busy(false); cards[0]?.focus(); }
      else if (window.matchMedia('(max-width: 650px)').matches) {
        fields.query.blur();
        (cards[0] || el('status')).scrollIntoView({block:'center'});
      }
    } catch(error) { if (version===check) handleError(error); }
    finally { if(version===check) busy(false); }
  }
  async function context(side) {
    const check=++version;
    note('Opening conversation…'); busy(true);
    const earlier=side==='before', later=side==='after';
    const id=earlier ? inThread[0].id : later ? inThread.at(-1).id : selected;
    try {
      const data=await call({ action:'context',id,revision,before:later?0:10,after:earlier?0:10 });
      if(version!==check) return;
      if(!later) hasEarlier=data.hasEarlier;
      if(!earlier) hasLater=data.hasLater;
      const previous=side==='center' ? [] : inThread;
      const combined=earlier ? [...data.items,...previous] : [...previous,...data.items];
      inThread=Array.from(new Map(combined.map(r=>[r.id,r])).values());
      el('find').hidden=true; el('conversation').hidden=false;
      el('before').hidden=!hasEarlier; el('after').hidden=!hasLater;
      el('scope').textContent=inThread[0].threadQuality==='isolated' ?
        'The backup does not identify this conversation reliably. Only this message is shown.' :
        'Nearby messages may fall outside your search filters. Open the source for complete wording and participant roles.';
      const nodes=inThread.map(hit=>row(hit,true));
      el('thread').replaceChildren(...nodes);
      busy(false); note('');
      const focus=side==='center'?el('selected'):earlier?nodes[0]:nodes.at(-1);
      focus.tabIndex=-1; focus.focus({preventScroll:true}); focus.scrollIntoView({block:'center'});
    } catch(error) { if(version===check) handleError(error); }
    finally { if(version===check) busy(false); }
  }
  el('back').addEventListener('click',()=>{
    version++; busy(false); note(''); el('conversation').hidden=true; el('find').hidden=false;
    inThread=[]; el('thread').replaceChildren();
    origin?.focus({preventScroll:true}); window.scrollTo(0,scrollTop);
  });
  el('clear').addEventListener('click',()=>{ clearResults(); form.reset(); hints(); fields.query.focus(); });
  form.addEventListener('input',()=>{ clearResults(); hints(); });
  form.addEventListener('submit',e=>{ e.preventDefault(); void search(); });
  el('next').addEventListener('click',()=>search(true));
  el('before').addEventListener('click',()=>context('before'));
  el('after').addEventListener('click',()=>context('after'));
  el('close').addEventListener('click',closeSource);
  dialog.addEventListener('close',()=>{ if (!dialog.open) closeSource(); });
  return {open,reset,describe};
}
