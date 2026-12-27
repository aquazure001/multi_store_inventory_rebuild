const {test,before,after}=require('node:test');
const {initializeTestEnvironment,assertSucceeds,assertFails}=require('@firebase/rules-unit-testing');
const {getDoc,doc,setDoc,updateDoc,Timestamp}=require('firebase/firestore');
const fs=require('node:fs');
const path=require('node:path');
const id='a'.repeat(64);
let env;
const claims=(extra={})=>({firebase:{sign_in_provider:'custom'},email:'fake@example.invalid',tanomu_sso:true,tanomu_sso_id:id,tanomu_sso_revision:'revision1',tanomu_sso_until:Date.now()+300000,...extra});
const db=(uid='fake-one',extra={})=>env.authenticatedContext(uid,claims(extra)).firestore();
const ref=(d)=>doc(d,'users/fake-one');
before(async()=>{
  env=await initializeTestEnvironment({projectId:'demo-sso-inventory',firestore:{rules:fs.readFileSync(path.join(__dirname,'../../firestore.rules'),'utf8')}});
  await env.withSecurityRulesDisabled(async c=>{
    await setDoc(ref(c.firestore()),{role:'member',orgId:'fake-org'});
    await setDoc(doc(c.firestore(),'private_sso_config','pilot'),{uid:'fake-one',tenant:'fake-org',enabled:true});
    await setDoc(doc(c.firestore(),'orgs','fake-org'),{approved:true});
    await setDoc(doc(c.firestore(),'users','fake-other'),{orgId:'other',role:'member'});
    await setDoc(doc(c.firestore(),'private_sso_sessions',id),{uid:'fake-one',tenant:'fake-org',revision:'revision1',expiresAt:Timestamp.fromMillis(Date.now()+300000),active:true,privilegedApproved:false});
  });
});
after(async()=>{await env?.cleanup()});
test('existing password login still allowed',async()=>assertSucceeds(getDoc(ref(env.authenticatedContext('fake-one',{firebase:{sign_in_provider:'password'}}).firestore()))));
test('active SSO session allowed, private session inaccessible',async()=>{
  const d=db();await assertSucceeds(getDoc(ref(d)));
  await assertFails(getDoc(doc(d,'private_sso_sessions',id)));await assertFails(updateDoc(doc(d,'private_sso_sessions',id),{active:true}));
});
test('expired, nonexistent, wrong UID/revision, missing SSO claims denied',async()=>{
  await assertFails(getDoc(ref(db('fake-one',{tanomu_sso_until:Date.now()-1000}))));
  await assertFails(getDoc(ref(db('fake-one',{tanomu_sso_id:'b'.repeat(64)}))));
  await assertFails(getDoc(ref(db('fake-other'))));
  await assertFails(getDoc(ref(db('fake-one',{tanomu_sso_revision:'other'}))));
  await assertFails(getDoc(ref(env.authenticatedContext('fake-one',{firebase:{sign_in_provider:'custom'}}).firestore())));
});
test('session revocation denies immediately',async()=>{
  await env.withSecurityRulesDisabled(async c=>updateDoc(doc(c.firestore(),'private_sso_sessions',id),{active:false}));
  await assertFails(getDoc(ref(db())));
});

test('machine identity can get only the pilot profile, org and session; no general inventory access',async()=>{
  const service=env.authenticatedContext('tanomu-sso-service-v1',{firebase:{sign_in_provider:'custom'},tanomu_sso_service:true}).firestore();
  await assertSucceeds(getDoc(doc(service,'users/fake-one')));
  await assertFails(getDoc(doc(service,'users/fake-other')));
  await assertSucceeds(getDoc(doc(service,'orgs/fake-org')));
  await assertFails(getDoc(doc(service,'orgs/other')));
  await assertFails(updateDoc(doc(service,'users/fake-one'),{role:'admin'}));
  await assertFails(getDoc(doc(service,'inventory_shared_v1/org_fake-org__products')));
  await assertFails(updateDoc(doc(service,'private_sso_config/pilot'),{uid:'fake-other'}));
  const newId='c'.repeat(64),now=Date.now();
  const good={uid:'fake-one',tenant:'fake-org',revision:'d'.repeat(64),sourceUid:'fake-tanomu',sourceAuthTime:now,until:now+3500000,expiresAt:Timestamp.fromMillis(now+100000),active:true,privilegedApproved:false};
  await assertSucceeds(setDoc(doc(service,'private_sso_sessions',newId),good));
  await assertFails(setDoc(doc(service,'private_sso_sessions','e'.repeat(64)),{...good,uid:'fake-other'}));
  await assertFails(updateDoc(doc(service,'private_sso_sessions',newId),{uid:'fake-other'}));
  await assertSucceeds(updateDoc(doc(service,'private_sso_sessions',newId),{active:false}));
  await assertFails(updateDoc(doc(service,'private_sso_sessions',newId),{active:true}));
});
