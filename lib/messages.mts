import { AppError, uuid } from './http.mts';

type Input = Record<string, unknown>;
const invalid = (message = 'Check your message search filters.') => { throw new AppError(400, message); };

function object(value: unknown, allowed: string[]): Input {
  if (!value || typeof value !== 'object' || Array.isArray(value) ||
      Object.keys(value).some(k => !allowed.includes(k))) invalid();
  return value as Input;
}

function field(value: unknown, max: number): string {
  if (typeof value !== 'string' || !value.trim() || [...value].length > max || /[\0\uD800-\uDFFF]/u.test(value)) {
    throw new AppError(400, 'Check the search text and its length.');
  }
  return value.trim();
}

function choice(value: unknown, options: string[]) {
  if (value !== undefined && !options.includes(value as string)) invalid();
}

function count(value: unknown, min: number, max: number) {
  if (value !== undefined && (!Number.isInteger(value) || Number(value) < min || Number(value) > max)) invalid();
}

function anchor(value: Input) {
  uuid(value.id);
  if (typeof value.revision !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(value.revision)) invalid();
}

function day(value: unknown) {
  if (value === undefined) return;
  if (typeof value !== 'string' || !/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(value) || value.startsWith('0000') ||
      !Number.isFinite(Date.parse(value)) || new Date(value).toISOString().slice(0, 10) !== value) invalid('Choose a valid date.');
}

export function messageInput(body: Input) {
  const arg = { ...body };
  if (arg.action === 'context' || arg.action === 'read') {
    object(arg, ['action', 'id', 'revision', ...(arg.action === 'context' ? ['before', 'after'] : [])]);
    anchor(arg);
    count(arg.before, 0, 20);
    count(arg.after, 0, 20);
    return { rpc: arg.action === 'context' ? 'message_context_v1' : 'read_message_v1', arg };
  }
  if (arg.action !== 'search') invalid();
  const filters = ['query', 'participant', 'from', 'to', 'direction', 'channel', 'hasAttachment'];
  object(arg, ['action', 'mode', 'timeZone', 'order', 'limit', 'after', ...filters]);
  if (!filters.some(k => Object.hasOwn(arg, k))) invalid('Enter a word, person, address or filter.');
  choice(arg.mode, ['words', 'phrase']);
  choice(arg.direction, ['received', 'sent']);
  choice(arg.channel, ['sms', 'mms']);
  choice(arg.order, ['newest', 'oldest']);
  count(arg.limit, 1, 50);
  if (arg.hasAttachment !== undefined && typeof arg.hasAttachment !== 'boolean') invalid();
  if (arg.query !== undefined) {
    arg.query = field(arg.query, 500);
    if (arg.mode !== 'phrase' && !/[\p{L}\p{N}]/u.test(arg.query as string)) invalid('Try Exact phrase for symbols or emoji.');
  } else if (arg.mode !== undefined) invalid();
  if (arg.participant !== undefined) {
    const party = object(arg.participant, ['by', 'value']);
    if (party.by !== 'name' && party.by !== 'address') invalid();
    arg.participant = { by: party.by, value: field(party.value, 200) };
  }
  if (arg.after !== undefined) anchor(object(arg.after, ['id', 'revision']));
  day(arg.from); day(arg.to);
  if (typeof arg.from === 'string' && typeof arg.to === 'string' && arg.from > arg.to) invalid('Choose an end date on or after the start date.');
  if (arg.timeZone !== undefined) {
    const zone = field(arg.timeZone, 64);
    if (!/^(UTC|[A-Za-z_]+\/[A-Za-z0-9_+/-]+)$/.test(zone) || zone !== arg.timeZone) invalid();
    try { new Intl.DateTimeFormat('en', { timeZone: zone }); } catch { invalid('Choose a valid time zone.'); }
  }
  return { rpc: 'search_messages_v1', arg };
}

// Never forward upstream error messages, private fields or an invalid success.
export function messageResult(result: unknown, action: unknown) {
  const value = result as Input;
  const errors: Record<number, string> = {
    400: 'Check your filters. Try Exact phrase for symbols or emoji.',
    403: 'Your active vault is unavailable.',
    404: 'This message is unavailable.',
    409: 'Your message history changed. Run the search again.',
    413: 'This message exceeds the supported display size.',
    429: 'Too many requests. Try again in a minute.',
    504: 'Search timed out. Narrow the date range or add a filter.',
  };
  if (typeof value?.status === 'number' && Object.hasOwn(errors, value.status)) {
    throw new AppError(value.status, errors[value.status]);
  }
  if (!value || value.action !== action || typeof value.revision !== 'string' ||
      (action === 'read' ? !value.message || !Array.isArray(value.citations) || !Array.isArray(value.participants)
        : !Array.isArray(value.items) || value.items.length > (action === 'search' ? 50 : 41))) {
    throw new AppError(503, 'Message history is temporarily unavailable.');
  }
  if (new TextEncoder().encode(JSON.stringify(value)).byteLength > 524288) {
    throw new AppError(413, errors[413]);
  }
  return value;
}
