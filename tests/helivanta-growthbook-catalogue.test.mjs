import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { validateCatalogue, reconcileCatalogue } from '../charts/thirdparty/growthbook/files/helivanta-catalogue.mjs';
const schema = JSON.parse(await readFile(new URL('../charts/apps/onboarding-service/values.schema.json',import.meta.url))).properties.helivantaFeatureCatalogue.properties.catalogue;
const catalogue = {version:1,policy_version:'r1',capabilities:[{key:'team_accounts',owner:'platform',eligible:true,dependencies:[]}]};
test('rejects malformed and unreviewed catalogues before provider calls',async()=>{
 for(const bad of [ {...catalogue,constructor:{}}, {...catalogue,toString:"unexpected"}, {...catalogue,unknown:true}, {...catalogue,capabilities:[{...catalogue.capabilities[0],key:'bad-key'}]}, {...catalogue,capabilities:[...catalogue.capabilities,...catalogue.capabilities]}, {...catalogue,capabilities:[{...catalogue.capabilities[0],dependencies:['missing']}]}, {...catalogue,capabilities:[{...catalogue.capabilities[0],dependencies:['team_accounts']}]} ]) {
  assert.throws(()=>validateCatalogue(bad,schema));
 }
 let calls=0;
 await assert.rejects(reconcileCatalogue(async()=>{calls++;},catalogue,{...catalogue,policy_version:'different'},schema,'prj-helivanta'));
 assert.equal(calls,0);
});
test('creates production-enabled eligible flags once and preserves explicit console disables',async()=>{
 const features=[];const writes=[];
 const request=async(method,path,body)=>{
  if(method==='GET')return {features,hasMore:false};
  writes.push(body);features.push({...body,dateUpdated:'2026-11-17T00:00:00Z'});return {feature:features.at(-1)};
 };
 const result=await reconcileCatalogue(request,catalogue,catalogue,schema,'prj-helivanta');
 assert.equal(result.created,1);assert.equal(writes[0].defaultValue,'false');assert.deepEqual(writes[0].rules,[{type:'force',value:'true',allEnvironments:false,environments:['production'],enabled:true}]);
 features[0].rules=[{type:'force',value:'false',allEnvironments:false,environments:['production'],enabled:true}];
 await reconcileCatalogue(request,catalogue,catalogue,schema,'prj-helivanta');
 assert.equal(writes.length,1);
 assert.equal(features[0].rules[0].value,'false');
});
test('preflights all existing definitions before any create',async()=>{
 const config={...catalogue,capabilities:[...catalogue.capabilities,{key:'staff_core',owner:'workforce',eligible:true,dependencies:['team_accounts']}]};
 let writes=0;
 await assert.rejects(reconcileCatalogue(async(method)=>{if(method!=='GET')writes++;return {hasMore:false,features:[{id:'helivanta.release.staff_core',project:'foreign'}]};},config,config,schema,'prj-helivanta'));
 assert.equal(writes,0);
});
test('recovers partial progress after a lost create response without resetting values',async()=>{
 const config={...catalogue,capabilities:[...catalogue.capabilities,{key:'staff_core',owner:'workforce',eligible:true,dependencies:['team_accounts']}]};
 const features=[];let attempted=0;let lose=true;
 const request=async(method,path,body)=>{
  if(method==='GET')return {features,hasMore:false};
  attempted++;features.push(body);
  if(lose){lose=false;throw new Error('lost response');}
  return {feature:body};
 };
 await assert.rejects(reconcileCatalogue(request,config,config,schema,'prj-helivanta'),/lost response/);
 const result=await reconcileCatalogue(request,config,config,schema,'prj-helivanta');
 assert.equal(attempted,2);assert.equal(result.created,1);assert.equal(result.preserved,1);
});
test('pilot metadata is reviewed and cannot silently expand dependency eligibility',async()=>{
 const pilot={...catalogue,capabilities:[{key:'pharmacy_stock',owner:'pharmacy',eligible:false,pilot_eligible:true,dependencies:[]},{key:'pharmacy_counter',owner:'pharmacy',eligible:false,pilot_eligible:true,dependencies:['pharmacy_stock']}]};
 validateCatalogue(pilot,schema);
 const unreviewed=structuredClone(pilot);delete unreviewed.capabilities[0].pilot_eligible;
 assert.throws(()=>validateCatalogue(unreviewed,schema),/Ineligible pilot dependency/);
 const released=structuredClone(pilot);delete released.capabilities[1].pilot_eligible;
 let calls=0;
 await assert.rejects(reconcileCatalogue(async()=>{calls++;},pilot,released,schema,'prj-helivanta'),/differs from deployed/);
 assert.equal(calls,0);
});

test('keeps incomplete and pilot-only definitions off and never promotes existing defaults',async()=>{
 const config={...catalogue,capabilities:[...catalogue.capabilities,
  {key:'pharmacy_catalogue',owner:'pharmacy',eligible:false,pilot_eligible:true,dependencies:[]},
  {key:'unreleased',owner:'platform',eligible:false,dependencies:[]}]};
 const features=[];
 const request=async(method,path,body)=>{
  if(method==='GET')return {features,hasMore:false};
  features.push(body);return {feature:body};
 };
 await reconcileCatalogue(request,config,config,schema,'prj-helivanta');
 assert.deepEqual(features.slice(1).map(feature=>feature.rules),[[],[]]);
 const promoted=structuredClone(config);promoted.capabilities[1].eligible=true;
 await reconcileCatalogue(request,promoted,promoted,schema,'prj-helivanta');
 assert.deepEqual(features[1].rules,[]);
 assert.equal(features.length,3);
});
