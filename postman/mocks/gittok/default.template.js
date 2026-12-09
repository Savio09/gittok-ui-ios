// Local-only contract simulation. Canonical fixtures retain their reviewed payloads.
// Additional hand-authored presentation fixtures are explicitly identified below.
// Scenarios simulate HTTP failures; they are not live GitHub responses.
const http = require('http');
const crypto = require('crypto');
const ownerRuns = new Map();
const profileRequests = {feeds:0, previews:0, posts:0};
const fixtures = /* GENERATED_FIXTURES */ {};
// Hand-authored walkthrough HTTP fixture only; never a runtime capture.
const walkthroughFixture = {"source":{"id":"example/row-report","owner":"example","name":"row-report","slug":"example/row-report","kind":"library","kind_evidence_status":"inferred","evidence_mode":"not_executed","language":"Go","description":"Scripted client fixture: turn rows into a report.","github_url":"https://github.com/example/row-report","sections":[{"kind":"idea","title":"Repository descriptions","body":"Waiting for the scripted walkthrough response.","evidence_mode":"not_executed"}]},"ready":{"id":"example/row-report","owner":"example","name":"row-report","slug":"example/row-report","kind":"library","kind_evidence_status":"inferred","evidence_mode":"not_executed","language":"Go","description":"Scripted client fixture: turn rows into a report.","github_url":"https://github.com/example/row-report","presentation":"walkthrough","sections":[{"id":"fixture-scene-purpose","kind":"idea","title":"The idea","body":"This test project turns incoming rows into a report.","claims":[{"id":"fixture-statement-purpose","label":"This test project turns incoming rows into a report.","source":{"kind":"file","ref":"report.go","lines":"1-1","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L1-L1"},"excerpt":"// Turn incoming rows into a report.","explanation":"Hand-authored contract simulation; no live model or target execution.","supports":"This test project turns incoming rows into a report.","limit":"Scripted fixture for client presentation only.","evidence_status":"inferred","confidence":"uncertain"}],"evidence_mode":"not_executed"},{"id":"fixture-scene-workflow","kind":"how","title":"One workflow","body":"A caller passes rows to Summarize.\n\nSummarize aggregates the rows into totals.\n\nThe totals become the returned report.","claims":[{"id":"fixture-statement-action","label":"A caller passes rows to Summarize.","source":{"kind":"file","ref":"report.go","lines":"2-2","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L2-L2"},"excerpt":"func Summarize(rows []Row) Report {","explanation":"Hand-authored contract simulation; no live model or target execution.","supports":"A caller passes rows to Summarize.","limit":"Scripted fixture for client presentation only.","evidence_status":"inferred","confidence":"uncertain"},{"id":"fixture-statement-mechanism","label":"Summarize aggregates the rows into totals.","source":{"kind":"file","ref":"report.go","lines":"3-3","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L3-L3"},"excerpt":"totals := aggregate(rows)","explanation":"Hand-authored contract simulation; no live model or target execution.","supports":"Summarize aggregates the rows into totals.","limit":"Scripted fixture for client presentation only.","evidence_status":"inferred","confidence":"uncertain"},{"id":"fixture-statement-result","label":"The totals become the returned report.","source":{"kind":"file","ref":"report.go","lines":"4-4","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L4-L4"},"excerpt":"return Report{Totals: totals}","explanation":"Hand-authored contract simulation; no live model or target execution.","supports":"The totals become the returned report.","limit":"Scripted fixture for client presentation only.","evidence_status":"inferred","confidence":"uncertain"}],"evidence_mode":"not_executed"}]}};
// Explicit storyboard HTTP fixture; synthetic presentation data, no model/runtime proof.
const visualWalkthroughFixture = {"source":{"id":"example/row-report","owner":"example","name":"row-report","slug":"example/row-report","kind":"library","kind_evidence_status":"inferred","evidence_mode":"not_executed","language":"Go","description":"Scripted client fixture: turn rows into a report.","github_url":"https://github.com/example/row-report","sections":[{"kind":"idea","title":"Reading the project","body":"Explicit local HTTP fixture for native visual playback.","evidence_mode":"not_executed"}]},"ready":{"id":"example/row-report","owner":"example","name":"row-report","slug":"example/row-report","kind":"library","kind_evidence_status":"inferred","evidence_mode":"not_executed","language":"Go","description":"Scripted client fixture: turn rows into a report.","github_url":"https://github.com/example/row-report","presentation":"walkthrough","sections":[{"id":"scene-fixture-purpose","kind":"idea","title":"The idea","body":"Turn a table of rows into a short report that is easy to share.","claims":[{"id":"statement-fixture-purpose","label":"Purpose","source":{"kind":"file","ref":"report.go","lines":"1-1","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L1-L1"},"excerpt":"// Turn rows into a report.","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"Turn a table of rows into a short report that is easy to share.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"concept","title":"Rows become a report","lines":["Rows of data","A shareable report"],"focus":0,"cue":"report"}}],"evidence_mode":"not_executed","storyboard":{"version":1,"beats":[{"id":"beat-fixture-0","claim_id":"statement-fixture-purpose"}]}},{"id":"scene-fixture-workflow","kind":"how","title":"One useful path","body":"Pass input rows to the summarizer when you need totals for a report.\n\nInside the summarizer, aggregation turns the rows into totals.\n\nThe returned report contains a total computed from the input rows.","claims":[{"id":"statement-fixture-action","label":"Input","source":{"kind":"file","ref":"report.go","lines":"2-2","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L2-L2"},"excerpt":"func Summarize(rows []Row) Report {","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"Pass input rows to the summarizer when you need totals for a report.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"terminal","title":"Provide rows","lines":["rows := []Row{{Value: 2}, {Value: 3}}","Summarize(rows)"],"focus":1,"cue":"rows"}},{"id":"statement-fixture-mechanism","label":"Mechanism","source":{"kind":"file","ref":"report.go","lines":"3-3","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L3-L3"},"excerpt":"totals := aggregate(rows)","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"Inside the summarizer, aggregation turns the rows into totals.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"flow","title":"Follow the rows","lines":["Rows","Aggregate","Report"],"focus":2,"cue":"aggregation"}},{"id":"statement-fixture-result","label":"Result","source":{"kind":"file","ref":"report.go","lines":"4-4","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L4-L4"},"excerpt":"// The fixture aggregate adds row values.","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"The returned report contains a total computed from the input rows.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"comparison","title":"From input to report","lines":["Rows: 2, 3","Total: 5"],"focus":0,"cue":"total"}}],"evidence_mode":"not_executed","storyboard":{"version":1,"beats":[{"id":"beat-fixture-1","claim_id":"statement-fixture-action"},{"id":"beat-fixture-2","claim_id":"statement-fixture-mechanism"},{"id":"beat-fixture-3","claim_id":"statement-fixture-result"}]}},{"id":"scene-fixture-design","kind":"stack","title":"A closer look","body":"One small function connects the input rows to the returned report.","claims":[{"id":"statement-fixture-design","label":"Design","source":{"kind":"file","ref":"report.go","lines":"5-8","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report.go#L5-L8"},"excerpt":"func Summarize(rows []Row) Report {\n\ttotals := aggregate(rows)\n\treturn Report{Totals: totals}\n}","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"One small function connects the input rows to the returned report.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"source","title":"report.go","lines":["func Summarize(rows []Row) Report {","\ttotals := aggregate(rows)","\treturn Report{Totals: totals}","}"],"focus":2,"cue":"function"}}],"evidence_mode":"not_executed","storyboard":{"version":1,"beats":[{"id":"beat-fixture-4","claim_id":"statement-fixture-design"}]}},{"id":"scene-fixture-handoff","kind":"handoff","title":"A place to explore","body":"Explore the summarizer and its tests to investigate how empty input should be handled.","claims":[{"id":"statement-fixture-handoff","label":"Next step","source":{"kind":"file","ref":"report_test.go","lines":"6-6","url":"https://github.com/example/row-report/blob/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/report_test.go#L6-L6"},"excerpt":"// Test empty input in the summarizer.","explanation":"Explicit hand-authored HTTP contract fixture; no live model or target execution.","supports":"Explore the summarizer and its tests to investigate how empty input should be handled.","limit":"Scripted native-presentation test only.","evidence_status":"inferred","confidence":"uncertain","visual":{"kind":"concept","title":"Explore the tests","lines":["Inspect edge cases","Read expected reports"],"focus":1,"cue":"tests"}}],"evidence_mode":"not_executed","storyboard":{"version":1,"beats":[{"id":"beat-fixture-5","claim_id":"statement-fixture-handoff"}]}}]}};
const walkthroughPolls = new Map();
const searchAttempts = new Map();
// Synthetic metadata fixture for finding a project absent from Discover; never a runtime or analysis claim.
const searchProject = {id:'example/unlisted-project',owner:'example',name:'unlisted-project',slug:'example/unlisted-project',kind:'other',language:'Swift',description:'Repository search transport fixture outside the Discover feed.',github_url:'https://github.com/example/unlisted-project'};
// Synthetic presentation data only; never included in Discover or ordinary queries.
const longSearchSlug = 'accessibility-fixture/long-repository-name-for-keyboard-and-large-text-navigation';
const longSearchProject = {id:longSearchSlug,owner:'accessibility-fixture',name:'long-repository-name-for-keyboard-and-large-text-navigation',slug:longSearchSlug,kind:'other',language:'TypeScript',description:'Synthetic search presentation data for long repository names. This deliberately extended description checks readable wrapping and the existing two-line summary while opening the matching metadata preview.',github_url:'https://github.com/'+longSearchSlug};
const load = name => fixtures[name];
const names = ['preview.inferred.json', 'pocketbase__pocketbase.preview.json', 'charmbracelet__glow.preview.json', 'rack__rack.preview.json'];
const previews = new Map(names.map(name => { const p = load(name); return [p.id, p]; }));
const cards = [...previews.values()].map(p => { const { sections, ...card } = p; return card; });
// Hand-authored source presentation fixtures only. These are not backend outputs,
// repository captures, runtime evidence, or evidence of classifier accuracy.
const presentationSources = {
 'p2-library': {id:'example/library',owner:'example',name:'library',slug:'example/library',kind:'library',kind_evidence_status:'inferred',evidence_mode:'not_executed',description:'',github_url:'https://github.com/example/library',sections:[
  {kind:'idea',title:'Declared API',claims:[{label:'Report API',source:{kind:'file',ref:'report.go'},explanation:'The API comment describes Summarize as turning rows into a report.',excerpt:'// Summarize turns rows into a report.',limit:'An API comment is an author statement; behavior was not executed.',evidence_status:'supported'}]},
  {kind:'stack',title:'Declared stack',claims:[{label:'Go module',source:{kind:'file',ref:'go.mod'},explanation:'go.mod declares the example/report module.',limit:'A module declaration does not prove installation or runtime behavior.',evidence_status:'supported'}]},
  {kind:'decision',title:'Coverage notes',body:'No README was included in this hand-authored presentation fixture.'}
 ]},
 'p2-backend': {id:'example/backend',owner:'example',name:'backend',slug:'example/backend',kind:'backend',kind_evidence_status:'inferred',evidence_mode:'not_executed',description:'',github_url:'https://github.com/example/backend',sections:[
  {kind:'stack',title:'Declared stack',claims:[{label:'Express declaration',source:{kind:'file',ref:'package.json'},explanation:'package.json declares express as a dependency.',limit:'A declaration does not verify installation, request handling or runtime behavior.',evidence_status:'supported'}]},
  {kind:'decision',title:'Coverage notes',body:'The README in this hand-authored presentation fixture contains only a project heading.'}
 ]},
 'p2-frontend': load('context-source-report.json'),
 'p2-partial': load('preview.partial.json')
};
const modes = new Set(['profile-policy','empty','unavailable','malformed','slow','paginated','captured','presentation','walkthrough','visual-walkthrough','source-context','walkthrough-failed', ...Object.keys(presentationSources)]);
http.createServer((req,res) => {
 const u = new URL(req.url, 'http://localhost');
 const parts = u.pathname.split('/').filter(Boolean);
 if (process.env.GITTOK_DIRECT_ROUTING === '1') {
  if (parts.shift() !== 'gittok') { res.writeHead(501); return res.end('Unknown simulation member'); }
 }
 let ownerRun, ownerMode;
 if (parts[0] === 'owner' && /^[0-9a-f-]{36}$/i.test(parts[1] || '') && ['paused','ready','retry','identity-mismatch','existing-child','paid-withdrawal','walkthrough','visual-walkthrough','source-context','walkthrough-failed'].includes(parts[2])) {
  parts.shift(); ownerRun = parts.shift(); ownerMode = parts.shift();
 }
 const mode = ownerRun ? (modes.has(ownerMode) ? ownerMode : 'owner-' + ownerMode) : modes.has(parts[0]) ? parts.shift() : 'default';
 const route = '/' + parts.join('/');
 const send = (code,body) => { const bytes=Buffer.from(JSON.stringify(body)); res.writeHead(code, {'Content-Type':'application/json','Cache-Control':'no-store','GitTok-Receipt-SHA256':crypto.createHash('sha256').update(bytes).digest('hex'),...(route.endsWith('/successor-advice') ? {'GitTok-Action-Advice-SHA256':crypto.createHash('sha256').update(bytes).digest('hex')} : {})}); res.end(bytes); console.log(JSON.stringify({method:req.method,path:u.pathname,status:code,mode})); };
 // Hand-authored profile presentation fixture; no backend capture or provider work.
 if (mode === 'profile-policy') {
  if (route === '/fixture/metrics' && req.method === 'GET') return send(200,profileRequests);
  if (req.method === 'POST') profileRequests.posts++;
  if (req.method === 'GET' && route === '/v1/feed') profileRequests.feeds++;
  if (req.method === 'GET' && route.endsWith('/preview')) profileRequests.previews++;
  const languages = ['Go','Rust','Zig','C#','Objective-C','Svelte','Rust'];
  const projects = languages.map((language,index) => ({id:'profile/project-'+index,github_id:900+index,owner:'profile',name:'project-'+index,slug:'profile/project-'+index,kind:'backend',kind_evidence_status:'inferred',language,description:'Synthetic profile presentation project.',github_url:'https://github.com/profile/project-'+index}));
  if (req.method === 'GET' && route === '/v1/feed') return send(200,u.searchParams.get('cursor')==='profile-page-two' ? {items:projects.slice(6)} : {items:projects.slice(0,6),next_cursor:'profile-page-two'});
  const match = route.match(/^\/v1\/repos\/profile\/project-(\d+)\/preview$/);
  if (req.method === 'GET' && match && projects[Number(match[1])]) return send(200,{...projects[Number(match[1])],language:'Rust',fit:{summary:'A generic repository summary, not a personal recommendation.'}});
  return send(501,{error:'Profile fixture route not simulated.'});
 }
 if (ownerRun && !modes.has(ownerMode)) {
  if (!ownerRuns.has(ownerRun)) ownerRuns.set(ownerRun,{posts:0,gets:0,sources:0,advice:0,keys:[],receipts:new Map(),withdrawalWaiters:[],holdWithdrawal:false,withdrawn:false});
  const run=ownerRuns.get(ownerRun);
  if (route === '/fixture/metrics' && req.method === 'GET') return send(200,{posts:run.posts,gets:run.gets,sources:run.sources,advice:run.advice,keys:run.keys,...(ownerMode==='existing-child'?{childPosts:run.childPosts||0,childBody:run.childBody}: {})});
  if (ownerMode === 'ready' && route === '/fixture/interrupt-status' && req.method === 'POST') {
   run.interruptStatus = true;
   return send(200, {armed:true});
  }
  if (route === '/fixture/hold-source' && req.method === 'POST') { run.holdSource=true;run.sourceWaiters=[];return send(200,{held:true}); }
  if (['/fixture/release-source-denied','/fixture/release-source-transient'].includes(route) && req.method === 'POST') { run.sourceStatus=route.endsWith('transient')?503:404;run.holdSource=false;const waiting=run.sourceWaiters.splice(0);for(const release of waiting)release();return send(200,{released:waiting.length}); }
  if (route === '/fixture/recover-source' && req.method === 'POST') { run.sourceStatus=0;return send(200,{recovered:true}); }
  if (['/fixture/source-unavailable','/fixture/source-transient'].includes(route) && req.method === 'POST') { run.sourceStatus=route.endsWith('unavailable')?404:503;return send(200,{status:run.sourceStatus}); }
  if (ownerMode === 'paid-withdrawal' && route === '/fixture/arm-withdrawal' && req.method === 'POST') { run.holdWithdrawal=true; return send(200,{armed:true}); }
  if (ownerMode === 'paid-withdrawal' && route === '/fixture/release-withdrawal' && req.method === 'POST') {
   run.withdrawn=true;run.holdWithdrawal=false;const waiting=run.withdrawalWaiters.splice(0);for(const release of waiting)release();return send(200,{released:waiting.length});
  }
  if (ownerMode === 'paid-withdrawal' && route === '/fixture/newer-source' && req.method === 'POST') { run.newerSource=true;return send(200,{updated:true}); }
  const originalSource=previews.get('cli/cli');
  const source=['identity-mismatch','existing-child','paid-withdrawal'].includes(ownerMode) ? {...originalSource,github_id:42} : originalSource;
  if (route === '/v1/feed' && req.method === 'GET') return send(200,{items:[source]});
  if (route === '/v1/repos/cli/cli/preview' && req.method === 'GET') {
   run.sources++;
   const respond=()=>{
   if (run.sourceStatus) return send(run.sourceStatus,{error:'Explicit source return status fixture.'});
   if (ownerMode === 'existing-child' && run.sources > 1) return send(200,{...source,github_id:43});
   if (ownerMode === 'identity-mismatch' && run.sources === 3) return send(503,{error:'Explicit source refresh failure fixture.'});
   if (ownerMode === 'identity-mismatch' && run.sources === 2) return send(200,{...source,github_id:43});
   if (ownerMode === 'retry' && run.sources !== 2) return send(503,{error:'Explicit source refresh failure fixture.'});
   return send(200,ownerMode === 'paid-withdrawal' && run.newerSource ? {...source,description:'New independent source survives historical withdrawal'} : source);
   };
   if (run.holdSource) { run.sourceWaiters.push(respond);return; }
   return respond();
  }
  if (req.headers.authorization !== 'Bearer offline-session-fixture') return send(401,{error:'Synthetic session required.'});
  // Synthetic UI advice only; this is not backend-produced financial eligibility evidence.
  const adviceMatch=route.match(/^\/v1\/walkthroughs\/([^/]+)\/successor-advice$/);
  if (['identity-mismatch','existing-child'].includes(ownerMode) && adviceMatch && req.method === 'POST') {
   const id=adviceMatch[1]; if(!run.receipts.has(id))return send(404,{error:'Unknown fixture receipt'});
   let input='';req.on('data',chunk=>{input+=chunk;});req.on('end',()=>{
    let target;try{target=JSON.parse(input).expected_github_id;}catch{return send(400,{error:'Invalid fixture target'});}
    if(!Number.isSafeInteger(target)||target<=0)return send(400,{error:'Invalid fixture target'});
    run.advice++;
    return send(200,{version:1,owner:'cli',name:'cli',expected_github_id:target,decision:'eligible',reason:'eligible',predecessor:{id,github_id:42,durable_state:'failed',durable_reason:'generation_failed',retry_until:'2020-01-01T00:00:00.000Z',availability:{state:'unavailable',reason:'receipt_expired'}}});
   });return;
  }
  if (route === '/v1/repos/cli/cli/walkthrough' && req.method === 'POST') {
   const key=req.headers['idempotency-key'];
   if (typeof key !== 'string' || !/^[A-Za-z0-9_:.-]{16,128}$/.test(key)) return send(400,{error:'Saved action key required.'});
   if (ownerMode === 'existing-child') {
    let input='';req.on('data',chunk=>{input+=chunk;});req.on('end',()=>{
     let body;try{body=JSON.parse(input);}catch{return send(400,{error:'Invalid fixture body'});}
     const id=crypto.createHash('sha256').update(ownerRun+key).digest('hex').slice(0,32);
     if (body && Object.keys(body).length===0) {
      if(run.parentID&&run.parentID!==id)return send(409,{error:'Fixture parent already exists'});
      run.parentID=id;run.parentKey=key;run.posts++;run.keys.push(key);run.receipts.set(id,{polls:0,child:false});
      return send(200,{id,state:'failed',github_id:42});
     }
     if(!body||Object.keys(body).sort().join(',')!=='expected_github_id,predecessor_receipt_id,request_version'||body.request_version!==2||body.expected_github_id!==43||body.predecessor_receipt_id!==run.parentID||key===run.parentKey||(run.childKey&&run.childKey!==key))return send(409,{error:'Exact existing-child binding required'});
     run.childKey=key;run.childBody=body;run.childPosts=(run.childPosts||0)+1;run.posts++;run.keys.push(key);run.receipts.set(id,{polls:0,child:true});
     return send(200,{id,state:'ready',github_id:43,preview:{...walkthroughFixture.ready,id:source.id,owner:source.owner,name:source.name,slug:source.slug,github_url:source.github_url,github_id:43,description:'Explicit child walkthrough fixture'}});
    });return;
   }
   const digest=crypto.createHash('sha256').update(ownerRun+key).digest('hex');
   const id=ownerMode==='identity-mismatch'?digest.slice(0,32):'receipt_'+digest.slice(0,24);
   run.posts++; run.keys.push(key); if (!run.receipts.has(id)) run.receipts.set(id,{polls:0});
   if (ownerMode === 'paid-withdrawal' && req.method === 'POST') return send(200,{id,state:'ready',github_id:42,preview:{...walkthroughFixture.ready,id:source.id,owner:source.owner,name:source.name,slug:source.slug,github_url:source.github_url,github_id:42,description:'Withdrawal fixture accepted paid description'}});
   if (ownerMode === 'identity-mismatch') return send(200,{id,state:'failed',github_id:42});
   return send(ownerMode === 'ready' ? 202 : 200,{id,state:ownerMode === 'ready' ? 'queued' : 'failed',poll_after_ms:250});
  }
  if (route.startsWith('/v1/walkthroughs/') && req.method === 'GET') {
   run.gets++; const id=route.split('/').pop(), receipt=run.receipts.get(id);
   if (!receipt) return send(404,{error:'Unknown fixture receipt; never retry POST.'});
   receipt.polls++;
   if (run.interruptStatus) {
    run.interruptStatus = false;
    return send(503, {error:'Temporary status read interruption'});
   }
   if (ownerMode === 'existing-child') return send(200,receipt.child?{id,state:'ready',github_id:43,preview:{...walkthroughFixture.ready,id:source.id,owner:source.owner,name:source.name,slug:source.slug,github_url:source.github_url,github_id:43,description:'Explicit child walkthrough fixture'}}:{id,state:'failed',github_id:42});
   if (ownerMode === 'identity-mismatch') return send(200,{id,state:'failed',github_id:42});
   if (ownerMode === 'paid-withdrawal') {
    const unavailable=()=>send(200,{id,state:'unavailable',github_id:42,reason_code:'source_unavailable',unavailability_kind:'terminal'});
    if(run.withdrawn)return unavailable();
    if(run.holdWithdrawal){run.withdrawalWaiters.push(unavailable);return;}
    return send(200,{id,state:'ready',github_id:42,preview:{...walkthroughFixture.ready,id:source.id,owner:source.owner,name:source.name,slug:source.slug,github_url:source.github_url,github_id:42,description:'Withdrawal fixture accepted paid description'}});
   }
   const ready={...walkthroughFixture.ready,id:source.id,owner:source.owner,name:source.name,slug:source.slug,github_url:source.github_url};
   return send(200,ownerMode === 'ready' ? {id,state:'ready',preview:ready} : {id,state:'failed'});
  }
  return send(501,{error:'Owner fixture route not simulated.'});
 }
 if (presentationSources[mode]) {
  const source = presentationSources[mode];
  if (req.method === 'GET' && route === '/v1/feed') return send(200,{items:[source]});
  if (req.method === 'GET' && route === '/v1/repos/' + source.slug + '/preview') return send(200,source);
  return send(501,{error:'Source presentation fixture route not simulated.'});
 }
 if(mode === 'walkthrough' || mode === 'visual-walkthrough' || mode === 'source-context' || mode === 'walkthrough-failed') {
  const selectedWalkthrough = mode === 'source-context'
   ? {source: load('context-source-report.json'), ready: load('context-walkthrough-selected.json')}
   : mode === 'visual-walkthrough' ? visualWalkthroughFixture : walkthroughFixture;
  const repositoryRoute = '/v1/repos/' + selectedWalkthrough.source.slug;
  if(route === '/v1/feed' && req.method === 'GET') return send(200,{items:[selectedWalkthrough.source]});
  if(route === repositoryRoute + '/preview' && req.method === 'GET') return send(200,selectedWalkthrough.source);
  if (ownerRun && (req.headers.authorization !== 'Bearer offline-session-fixture' || (req.method === 'POST' && !/^[A-Za-z0-9_-]{16,128}$/.test(req.headers['idempotency-key']||'')))) return send(401,{error:'Synthetic keyed session required.'});
  const id='0123456789abcdef0123456789abcdef';
  if(route === repositoryRoute + '/walkthrough' && req.method === 'POST') { if(mode === 'walkthrough-failed') return send(200,{id,state:'failed',poll_after_ms:0,message:'A source-grounded walkthrough could not be completed.'}); walkthroughPolls.set(id,0); return send(202,{id,state:'queued',poll_after_ms:250}); }
  if(route === '/v1/walkthroughs/'+id && req.method === 'GET') {
   const count=walkthroughPolls.get(id)||0;walkthroughPolls.set(id,count+1);
   return count===0 ? send(200,{id,state:'writing',stage:'writing',poll_after_ms:250}) : send(200,{id,state:'ready',poll_after_ms:0,preview:selectedWalkthrough.ready});
  }
 }
 if(req.method !== 'GET') return send(501,{error:'method not simulated'});
 // Explicit client-presentation transport fixture, not a repository runtime capture.
 if(route === '/capture.png') { res.writeHead(200, {'Content-Type':'image/png','Cache-Control':'no-store'}); return res.end(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAACAAAAAYCAYAAACbU/80AAAAP0lEQVR4nGP48Oj4f3zYObMOL6ZUP8OoA0YdMOqAAXcArS0gpH/UAaMOGHXAwDuA1hYQ0j/qgFEHjDpgwB0AAGFrofnMbAD9AAAAAElFTkSuQmCC','base64')); }
 if(route === '/healthz') return send(200,{status:'ok',simulation:true});
 if(mode === 'unavailable') { res.setHeader('Retry-After','2'); return send(503,{error:'GitHub temporarily unavailable'}); }
 if(mode === 'malformed') { res.writeHead(200,{'Content-Type':'application/json'}); console.log(JSON.stringify({path:u.pathname,status:200,mode})); return res.end('{broken'); }
 if(route === '/v1/repos/search') {
  const query=(u.searchParams.get('q')||'').trim();
  if(!query) return send(400,{error:'Enter a search.'});
  if(query==='offline') return send(503,{error:'Repository search is temporarily unavailable. Try again shortly.'});
  if(query==='nothing') return send(200,{items:[]});
  if(query==='accessibility-long-result') return send(200,{items:[longSearchProject]});
  if(query.startsWith('retry-')) { const count=searchAttempts.get(query)||0;searchAttempts.set(query,count+1);if(count===0)return send(503,{error:'Temporary search fixture failure.'}); }
  const second={...searchProject,id:'example/another-project',name:'another-project',slug:'example/another-project',github_url:'https://github.com/example/another-project'};
  return u.searchParams.get('cursor')==='search-page-two' ? send(200,{items:[searchProject,second]}) : send(200,{items:[searchProject],next_cursor:'search-page-two'});
 }
 if(route === '/v1/repos/example/unlisted-project/preview') return send(200,{...searchProject,sections:[{kind:'idea',title:'Outside the feed',body:searchProject.description,claims:[]}]});
 if(route === '/v1/repos/'+longSearchSlug+'/preview') return send(200,{...longSearchProject,sections:[{kind:'idea',title:'Long search result opened',body:longSearchProject.description,claims:[]}]});
 if(route === '/v1/feed') {
  const respond = () => {
   if(mode === 'empty') return send(200,{items:[]});
   if(mode === 'captured') return send(200,load('feed.captured.json'));
   if(mode === 'paginated') return u.searchParams.get('cursor') === 'page-two' ? send(200,{items:cards.slice(2)}) : send(200,{items:cards.slice(0,2),next_cursor:'page-two'});
   return send(200,{items:cards});
  };
  return mode === 'slow' ? setTimeout(respond,3000) : respond();
 }
 const match=route.match(/^\/v1\/repos\/([^/]+)\/([^/]+)\/preview$/);
 if(match) {
   const id=decodeURIComponent(match[1])+'/'+decodeURIComponent(match[2]);const p=previews.get(id);
   if(!p) return send(404,{error:'repository unavailable'});
   if(mode === 'presentation') {
    const value=JSON.parse(JSON.stringify(p));
    const url='http://127.0.0.1:'+String(process.env.GITTOK_TEST_PORT||18580)+'/gittok/capture.png';
    value.sections=Array.from({length:5},(_,i)=>({kind:'how',title:'Presentation fixture '+(i+1),media:{kind:'image',url,caption:'HTTP image transport fixture '+(i+1),evidence_mode:'not_executed'}})).concat(value.sections||[]);
    return send(200,value);
   }
   return send(200,p);
  }
 return send(501,{error:'route not simulated'});
}).listen(Number(process.env.PORT||18080),'127.0.0.1');
