import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { handleMessages } from '../netlify/functions/messages.mts';
import { messageInput } from '../lib/messages.mts';
import { recentRecords } from '../lib/backend.mts';
import knowledge from '../netlify/functions/knowledge.mts';

const contract = JSON.parse(await readFile('docs/my-messages/openapi.json'));
const post = contract.paths['/api/messages'].post;
const input = post.requestBody.content['application/json'].examples;
const output = post.responses[200].content['application/json'].examples;
const vault = { id: input.read.value.id, status: 'active', role: 'owner', deploymentProfile: 'managed_shared' };
const env = n => ({ PK_MESSAGES_ENABLED: 'true', VITE_SUPABASE_URL: 'https://synthetic.supabase.co',
  VITE_SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_test' })[n];
const request = (body = input.search.value, headers={}, method='POST') => new Request('https://test.example/api/messages',
  { method, headers: { authorization: 'Bearer abc.def.token', 'content-type': 'application/json', ...headers },
    body: method === 'POST' ? JSON.stringify(body) : undefined });
function mock(result, paths=[], changes={}) {
  return async (url, options) => {
    const path = new URL(url).pathname;
    paths.push(path);
    assert.equal(options.headers.Authorization, 'Bearer abc.def.token');
    assert.equal(options.headers.apikey, 'sb_publishable_test');
    assert.equal(new URL(url).search, '');
    const defaults = { '/auth/v1/user': { id: 'owner', email_confirmed_at: 'today' },
      '/rest/v1/rpc/app_access': { approved: true }, '/rest/v1/rpc/my_vault': vault };
    const body = Object.hasOwn(changes, path) ? changes[path] : defaults[path] ?? result;
    return body instanceof Response ? body : Response.json(body);
  };
}

test('only the three contracted RPCs receive a validated JSON POST with the authenticated bearer', async () => {
  for (const [action, route] of [['search','search_messages'],['read','read_message'],['context','message_context']]) {
    const paths = [];
    const res = await handleMessages(request(input[action].value), env, mock(output[action].value, paths));
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), output[action].value);
    assert.deepEqual(paths, ['/auth/v1/user','/rest/v1/rpc/app_access','/rest/v1/rpc/my_vault','/rest/v1/rpc/'+route+'_v1']);
    assert.equal(res.headers.get('cache-control'), 'no-store');
  }
});

test('message filters, ranges and nested keys fail closed', () => {
  const search = input.search.value;
  for (const params of [{limit:0},{limit:51},{limit:1.1},{channel:'all'},{hasAttachment:1},{query:' '},
    {query:'x'.repeat(501)},{participant:{by:'phone',value:'sample'}},{participant:{by:'name',value:'A',owner:'x'}},
    {after:{id:vault.id,revision:'x',source:'x'}},{from:'2025-02-29'},{from:'2025-04-01',to:'2025-03-31'},
    {timeZone:'nowhere'},{timeZone:'+00:00'},{mode:'words',query:'🧭'},{sourceUrl:'https://other.invalid'},
    {vault:vault.id},{direction:'delivered'},{order:'newer'},{query:'\0'}]) {
    assert.throws(() => messageInput({...search,...params}), e=>e.status===400);
  }
  for (const body of [{ action: 'search' }, { action: 'send' }, {...input.read.value,before:1},
    {...input.context.value,after:21},{...input.read.value,revision:'!'}])
    assert.throws(()=>messageInput(body),e=>e.status===400);
  assert.equal(messageInput({...search,query:'🧭'}).arg.query,'🧭');
  assert.equal(messageInput({action:'search',hasAttachment:false}).arg.hasAttachment,false);
});

test('disabled, anonymous, unconfirmed, unapproved, suspended and cross-origin requests fail safely', async () => {
  for (const [req, status, read=env, changes={}] of [
    [request(),404,()=>undefined], [request(undefined,{},'GET'),405],
    [request(undefined,{authorization:''}),401], [request(undefined,{origin:'https://other.invalid'}),403],
    [request(undefined,{'content-type':'application/json-other'}),415], [request({query:'x'.repeat(17000)}),413],
    [request(),403,env,{'/auth/v1/user':{id:'unknown'}}], [request(),403,env,{'/rest/v1/rpc/app_access':{approved:false}}],
    [request(),403,env,{'/rest/v1/rpc/my_vault':null}],
  ]) {
    const paths = [];
    const res = await handleMessages(req,read,mock({},paths,changes));
    assert.equal(res.status,status);
    assert.equal(res.headers.get('cache-control'),'no-store');
    assert.ok((await res.json()).requestId);
    assert.ok(paths.length<4);
  }
});

test('unavailable, stale, hidden, limited and oversize responses never become empty pages or expose upstream errors', async () => {
  for (const [result,status] of [[null,503],[{status:404},404],[{status:409},409],
    [new Response('PRIVATE',{status:429}),429],[Response.json({code:'57014',reason:'PRIVATE'},{status:500}),504],
    [new Response('PRIVATE',{status:500}),503],[{...output.search.value,items:[{label:'x'.repeat(525000)}]},413]]) {
    const res = await handleMessages(request(),env,mock(result));
    assert.equal(res.status,status);
    assert.doesNotMatch(await res.text(),/PRIVATE|garden gate/);
  }
});

test('recent records and generic evidence exclude phone message parents before limit',async () => {
  await recentRecords(async path=>{
    assert.equal(new URL(path,'https://test.example').searchParams.get('record_type'),'neq.phone_message');
    return [];
  });
  const oldFetch=globalThis.fetch, oldNetlify=globalThis.Netlify;
  globalThis.Netlify={env:{get:env}};
  try {
    for (const [record_type,code] of [['phone_message',404],['note',200]]) {
      globalThis.fetch=async url=>{
        if(url.endsWith('/user')) return Response.json({id:'owner',email_confirmed_at:'today'});
        if(url.endsWith('/app_access')) return Response.json({approved:true});
        assert.equal(new URL(url).searchParams.get('parent.record_type'),'neq.phone_message');
        return Response.json([{id:vault.id,content:'test',parent:{record_type}}]);
      };
      const r=await knowledge(request({action:'passage',id:vault.id}));
      assert.equal(r.status,code);
      assert.doesNotMatch(await r.text(),/phone_message|record_type/);
    }
  } finally { globalThis.fetch=oldFetch; globalThis.Netlify=oldNetlify; }
});

test('browser omits empty filters, preserves full international address and rejects blank or reversed searches',async () => {
  const { messageFilters } = await import('../public/messages.js');
  const fields = {query:'',person:'',by:'address',timeZone:'America/New_York',order:'newest'};
  assert.throws(()=>messageFilters(fields));
  assert.throws(()=>messageFilters({...fields,from:'2025-10-10',to:'2025-10-09'}));
  const req = messageFilters({...fields,person:'+1 (202) 555-0142',attachment:'no'});
  assert.deepEqual(req,{action:'search',order:'newest',timeZone:fields.timeZone,
    participant:{by:'address',value:'+12025550142'},hasAttachment:false});
  assert.equal(messageInput(req).rpc,'search_messages_v1');
});

test('the browser module has no persistent cache, HTML injection, AI endpoint or public fixture data',async () => {
  const js=await readFile('public/messages.js','utf8');
  assert.doesNotMatch(js,/innerHTML|insertAdjacentHTML|localStorage|sessionStorage|indexedDB|location\.|\/api\/answer|fetch\(/);
  const { readdir }=await import('node:fs/promises');
  for(const name of await readdir('public')) assert.doesNotMatch(name,/\.(xml|sql|ndjson|zip|json|py)$/);
});
