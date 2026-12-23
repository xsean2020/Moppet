// Read-only real asset / real PetRig / real spring / four-weight skin diagnostic.
// Run from any directory: node <this file> [resource directory] [output path]
import { readFile, writeFile } from 'node:fs/promises';
import { registerHooks } from 'node:module';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { createHash } from 'node:crypto';
function defaultResources() {
 for(let directory=dirname(fileURLToPath(import.meta.url));;directory=dirname(directory)) {
  for(const root of [directory,resolve(directory,'Cleaner')]) {
   const resources=resolve(root,'Sources/Moppet/Pet/Resources');
   if(existsSync(resolve(resources,'mate-pet.html')))return resources;
  }
  if(directory===dirname(directory))throw new Error('Cannot locate repository resources; pass the resources directory explicitly');
 }
}
const res = pathToFileURL(resolve(process.argv[2] || defaultResources()) + '/');
registerHooks({ resolve(s,c,n) { return n(s === 'three' ? new URL('vendor/three.module.js',res).href : s,c); } });
const THREE = await import(new URL('vendor/three.module.js',res));
const { VRM, VRMUtils, VRMHumanoidLoaderPlugin, VRMSpringBoneLoaderPlugin, VRMSpringBoneCollider, VRMSpringBoneColliderShapePlane, VRMSpringBoneColliderShapeCapsule, VRMSpringBoneColliderShapeSphere } = await import(new URL('vendor/three-vrm.module.js',res));
const { VRMAnimationLoaderPlugin,createVRMAnimationClip } = await import(new URL('vendor/three-vrm-animation.module.js',res));
const html=await readFile(new URL('mate-pet.html',res),'utf8');
const start=html.indexOf('const BONE_NAMES = [');
const source=html.slice(start,html.lastIndexOf('// ---------------------------------------------------------------------------',html.indexOf('// Load VRM',start)));
function decode(b) { if(b.readUInt32LE(0)!==0x46546c67){const json=JSON.parse(b.toString());return {json,blob:Buffer.from(json.buffers[0].uri.split(',')[1],'base64')}} const len=b.readUInt32LE(12); return {json:JSON.parse(b.subarray(20,20+len)),blob:b.subarray(28+len)}; }
const assetBuffer=await readFile(process.env.HAIR_ASSET_PATH?pathToFileURL(process.env.HAIR_ASSET_PATH):new URL('Zome.vrm',res)); const asset=decode(assetBuffer);
function accessor(a,i) {
 const v=a.json.accessors[i], b=a.json.bufferViews[v.bufferView], w={SCALAR:1,VEC2:2,VEC3:3,VEC4:4,MAT4:16}[v.type];
 const [bytes,fn]={5121:[1,'readUInt8'],5123:[2,'readUInt16LE'],5125:[4,'readUInt32LE'],5126:[4,'readFloatLE']}[v.componentType];
 return Array.from({length:v.count},(_,i)=>Array.from({length:w},(_,k)=>a.blob[fn]((b.byteOffset||0)+(v.byteOffset||0)+i*(b.byteStride||w*bytes)+k*bytes)));
}
function hierarchy(j) {
 const nodes=j.nodes.map(e=>{const n=new THREE.Bone(); n.name=e.name||''; if(e.matrix){n.matrix.fromArray(e.matrix);n.matrix.decompose(n.position,n.quaternion,n.scale)}else {if(e.translation)n.position.fromArray(e.translation);if(e.rotation)n.quaternion.fromArray(e.rotation);if(e.scale)n.scale.fromArray(e.scale)} return n});
 j.nodes.forEach((e,i)=>(e.children||[]).forEach(c=>nodes[i].add(nodes[c])));
 const scene=new THREE.Group(); for(const i of j.scenes[j.scene||0].nodes)scene.add(nodes[i]); scene.updateMatrixWorld(true);
 return {scene,nodes,userData:{},parser:{json:j,getDependency:async(t,i)=>nodes[i],getDependencies:async()=>nodes}};
}
const testedAction=process.argv[4]||'wave';
const clipNames=[...new Set(['idle_01','wave','pose_01',testedAction])]; const clips={};
for(const name of clipNames){const a=decode(await readFile(new URL('Animations/'+name+'.vrma',res)));const g=hierarchy(a.json);
 g.animations=a.json.animations.map(an=>new THREE.AnimationClip(an.name,-1,an.channels.map(c=>{const s=an.samplers[c.sampler];const T=c.target.path==='rotation'?THREE.QuaternionKeyframeTrack:THREE.VectorKeyframeTrack; return new T(g.nodes[c.target.node].name+'.'+(c.target.path==='rotation'?'quaternion':'position'),accessor(a,s.input).flat(),accessor(a,s.output).flat(),s.interpolation==='STEP'?THREE.InterpolateDiscrete:THREE.InterpolateLinear)})));
 await new VRMAnimationLoaderPlugin(g.parser).afterRoot(g);clips[name]=g;
}
const legNames=new Set(['UpperLeg_l','LowerLeg_l','Foot_l','Toes_l','UpperLeg_r','LowerLeg_r','Foot_r','Toes_r']);
async function fixture(chibi,variant){
 const g=hierarchy(asset.json);await new VRMHumanoidLoaderPlugin(g.parser).afterRoot(g);await new VRMSpringBoneLoaderPlugin(g.parser).afterRoot(g);
 const vrm=new VRM({scene:g.scene,humanoid:g.userData.vrmHumanoid,springBoneManager:g.userData.vrmSpringBoneManager,meta:{metaVersion:'0'}});VRMUtils.rotateVRM0(vrm);
 const manager=vrm.springBoneManager;
 const groups=[...manager.colliderGroups]; const legGroups=groups.filter(gr=>legNames.has(gr.colliders[0]?.parent?.name));
 if(variant==='references')for(const j of manager.joints)if(/^Hair/.test(j.bone.name))j.colliderGroups=[...j.colliderGroups,...legGroups];
 if(variant==='capsules'||variant==='spheres'){
  const cs=[];for(const side of ['l','r'])for(const [part,child,radius] of [['UpperLeg','LowerLeg',+(process.argv[6]||.07)],['LowerLeg','Foot',+(process.argv[7]||.055)]]){
   const bone=g.nodes.find(n=>n.name===part+'_'+side),end=g.nodes.find(n=>n.name===child+'_'+side);
   if(variant==='spheres'){
    const count=Math.ceil(end.position.length()/+(process.argv[12]||.035));
    for(let i=0;i<=count;i++){const c=new VRMSpringBoneCollider(new VRMSpringBoneColliderShapeSphere({offset:end.position.clone().multiplyScalar(i/count),radius}));bone.add(c);cs.push(c)}
   }else{const c=new VRMSpringBoneCollider(new VRMSpringBoneColliderShapeCapsule({offset:new THREE.Vector3(),tail:end.position.clone(),radius}));bone.add(c);cs.push(c)}
  }
  for(const j of manager.joints)if(/^Hair/.test(j.bone.name))j.colliderGroups=[...j.colliderGroups,{colliders:cs}];
 }
 const meshes={};
 for(const name of ['Hair','Body','Stockings','Shoes']) {
  const ni=asset.json.nodes.findIndex(n=>n.name===name), en=asset.json.nodes[ni], m=asset.json.meshes[en.mesh], p=m.primitives[0],skin=asset.json.skins[en.skin];
  if(!m.primitives.every(pr=>JSON.stringify(pr.attributes)===JSON.stringify(p.attributes)))throw new Error(name+' primitives require distinct vertex buffers; update fixture before accepting this asset');
  const geom=new THREE.BufferGeometry();
  geom.setAttribute('position',new THREE.Float32BufferAttribute(accessor(asset,p.attributes.POSITION).flat(),3));
  geom.setAttribute('skinIndex',new THREE.Uint16BufferAttribute(accessor(asset,p.attributes.JOINTS_0).flat(),4));
  geom.setAttribute('skinWeight',new THREE.Float32BufferAttribute(accessor(asset,p.attributes.WEIGHTS_0).flat(),4));
  const indices=m.primitives.flatMap(pr=>accessor(asset,pr.indices).flat());geom.setIndex(indices);
  const mesh=new THREE.SkinnedMesh(geom,new THREE.MeshBasicMaterial({side:THREE.DoubleSide}));g.nodes[ni].add(mesh);
  mesh.bind(new THREE.Skeleton(skin.joints.map(i=>g.nodes[i]),accessor(asset,skin.inverseBindMatrices).map(m=>new THREE.Matrix4().fromArray(m))),new THREE.Matrix4());
  const legWeight=accessor(asset,p.attributes.JOINTS_0).map((ids,i)=>ids.reduce((v,id,k)=>v+(legNames.has(g.nodes[skin.joints[id]].name)?geom.attributes.skinWeight.array[i*4+k]:0),0));
  const hipsWeight=accessor(asset,p.attributes.JOINTS_0).map((ids,i)=>ids.reduce((v,id,k)=>v+(g.nodes[skin.joints[id]].name==='Hips'?geom.attributes.skinWeight.array[i*4+k]:0),0));
  meshes[name]={mesh,indices,legWeight,hipsWeight};
 }
 const root=new THREE.Group(),scene=new THREE.Scene();scene.add(root);root.add(vrm.scene);scene.updateMatrixWorld(true);
 const timers=[];let now=0;const camera=new THREE.PerspectiveCamera(30,1,.05,40), win={innerWidth:600,innerHeight:800};
 const PetRig=new Function('VRMSpringBoneCollider', 'VRMSpringBoneColliderShapePlane', 'THREE','avatarRoot','scene','camera','window','setTimeout','performance','bridge','audio','burst','BAKED_CLIP_NAMES','createVRMAnimationClip','shadow','spawnParticle',`
 const clamp=(v,a,b)=>Math.min(b,Math.max(a,v)),lerp=(a,b,t)=>a+(b-a)*t,damp=(a,b,l,dt)=>lerp(a,b,1-Math.exp(-l*dt)),smooth=t=>t*t*(3-2*t),DEG=Math.PI/180;
 ${source}\nreturn PetRig;`)(VRMSpringBoneCollider, VRMSpringBoneColliderShapePlane, THREE,root,scene,camera,win,(cb,d)=>timers.push({cb,at:now+d}),{now:()=>now},{log(){},error(e){throw e},post(){}},new Proxy({},{get:()=>()=>{}}),()=>{},clipNames,createVRMAnimationClip,new THREE.Mesh(new THREE.PlaneGeometry(),new THREE.MeshBasicMaterial()),()=>{});
 const rig=new PetRig(vrm);rig.nextGesture=Infinity;rig.nextBlink=Infinity;
 if(process.argv[8])for(const entry of rig.springSettings)if(/^HairBack/.test(entry.bone.name)){entry.baseHitRadius=+process.argv[8];entry.settings.hitRadius=+process.argv[8]}
 await rig.loadBakedClips(vrm,{loadAsync:async p=>clips[p.split('/').at(-1).replace('.vrma','')]});if(chibi)rig.setChibi(true,true);
 if(process.argv[11]==='no-reseed')timers.forEach(t=>t.done=true);
 if(process.argv[11]==='asset-gravity')for(const entry of rig.springSettings)if(/^Hair/.test(entry.bone.name)){entry.baseGravity=.25;entry.settings.gravityPower=.25}
 const timerEvents=[];const stepTimes=[];const springTimes=[];
 const originalUpdate=manager.update.bind(manager);manager.update=function(dt){const t=performance.now();const value=originalUpdate(dt);springTimes.push(performance.now()-t);return value};
 function step(){now+=1000/60;const t=performance.now();rig.update(1/60,now);stepTimes.push(performance.now()-t);root.updateMatrixWorld(true);rig.nextIdleSwitch=Infinity;for(const timer of timers)if(timer.at<=now&&!timer.done){timer.done=true;timer.cb();timerEvents.push({scheduledMs:timer.at,executedMs:now,frame:Math.round(now/(1000/60)),callback:'current PetRig.loadBakedClips delayed setInitState'})}}
 for(let i=0;i<240;i++)step();
 function points(name){const {mesh}=meshes[name],pos=mesh.geometry.attributes.position;return Array.from({length:pos.count},(_,i)=>{const p=mesh.applyBoneTransform(i,new THREE.Vector3().fromBufferAttribute(pos,i)).applyMatrix4(mesh.matrixWorld);if(![p.x,p.y,p.z].every(Number.isFinite))throw new Error(name+' non-finite skinned vertex '+i);return p})}
 return {rig,vrm,manager,meshes,step,points,nodes:g.nodes,legGroups,timerEvents,stepTimes,springTimes};
}
// Exact surface intersections: segment/triangle tests against skinned triangles,
// both hair edges -> leg triangles and leg edges -> hair triangles. No nearest
// vertex distance is used or interpreted as penetration.
function triRecord(a,b,c,meta){return {a,b,c,meta,min:new THREE.Vector3(Math.min(a.x,b.x,c.x),Math.min(a.y,b.y,c.y),Math.min(a.z,b.z,c.z)),max:new THREE.Vector3(Math.max(a.x,b.x,c.x),Math.max(a.y,b.y,c.y),Math.max(a.z,b.z,c.z))}}
function overlap(a,b){return a.min.x<=b.max.x&&a.max.x>=b.min.x&&a.min.y<=b.max.y&&a.max.y>=b.min.y&&a.min.z<=b.max.z&&a.max.z>=b.min.z}
function tree(ts){const min=new THREE.Vector3(Infinity,Infinity,Infinity),max=new THREE.Vector3(-Infinity,-Infinity,-Infinity);for(const t of ts){min.min(t.min);max.max(t.max)}if(ts.length<12)return {min,max,ts};const d=max.clone().sub(min),axis=d.x>d.y?(d.x>d.z?'x':'z'):(d.y>d.z?'y':'z');ts.sort((a,b)=>(a.min[axis]+a.max[axis])-(b.min[axis]+b.max[axis]));const mid=ts.length>>1;return {min,max,l:tree(ts.slice(0,mid)),r:tree(ts.slice(mid))}}
function candidates(n,t,out=[]){if(!overlap(n,t))return out;if(n.ts){for(const s of n.ts)if(overlap(s,t))out.push(s)}else{candidates(n.l,t,out);candidates(n.r,t,out)}return out}
const e1=new THREE.Vector3(),e2=new THREE.Vector3(),pvec=new THREE.Vector3(),tvec=new THREE.Vector3(),qvec=new THREE.Vector3(),dir=new THREE.Vector3();
function segmentTri(a,b,t){dir.subVectors(b,a);e1.subVectors(t.b,t.a);e2.subVectors(t.c,t.a);pvec.crossVectors(dir,e2);const det=e1.dot(pvec);if(Math.abs(det)<1e-12)return false;const inv=1/det;tvec.subVectors(a,t.a);const u=tvec.dot(pvec)*inv;if(u<0||u>1)return false;qvec.crossVectors(tvec,e1);const v=dir.dot(qvec)*inv;if(v<0||u+v>1)return false;const k=e2.dot(qvec)*inv;return k>1e-7&&k<1-1e-7}
function intersects(a,b){return segmentTri(a.a,a.b,b)||segmentTri(a.b,a.c,b)||segmentTri(a.c,a.a,b)||segmentTri(b.a,b.b,a)||segmentTri(b.b,b.c,a)||segmentTri(b.c,b.a,a)}
function audit(f){
 if(process.env.HAIR_PROFILE_ONLY==='1')return {clip:f.rig.currentClip,time:f.rig.currentAction?.time,surface:{Body:{intersectionPairs:null},Stockings:{intersectionPairs:null},Shoes:{intersectionPairs:null}},solver:{},profileOnly:true};
 const scale=1-.62*f.rig.chibi,hip=f.vrm.humanoid.getRawBoneNode('hips').getWorldPosition(new THREE.Vector3()).y;
 const hair=f.points('Hair'), hi=f.meshes.Hair.indices,ht=[];
 for(let i=0;i<hi.length;i+=3){const ids=hi.slice(i,i+3),ps=ids.map(j=>hair[j]);ht.push(triRecord(...ps,{triangle:i/3,vertices:ids}))}
 const result={};
 for(const name of ['Body','Stockings','Shoes']){
  const ps=f.points(name),{indices,legWeight,hipsWeight}=f.meshes[name],lt=[];
  for(let i=0;i<indices.length;i+=3){const ids=indices.slice(i,i+3);if(name!=='Body'||ids.some(j=>legWeight[j]>0))lt.push(triRecord(...ids.map(j=>ps[j]),{triangle:i/3,vertices:ids}))}
  const tr=tree(lt);let pairs=0,primaryPairs=0,mixedBoundaryPairs=0;const hset=new Set(),lset=new Set(),vset=new Set(),examples=[],mixedBoundaryPairsDetail=[];
  for(const h of ht)for(const l of candidates(tr,h))if(intersects(h,l)){pairs++;const primary=name!=='Body'||l.meta.vertices.every(v=>legWeight[v]>.8);if(primary)primaryPairs++;else {mixedBoundaryPairs++;mixedBoundaryPairsDetail.push({hairTriangle:h.meta.triangle,targetTriangle:l.meta.triangle,region:'mixed-hip-leg-boundary',targetLegWeights:l.meta.vertices.map(v=>legWeight[v]),targetHipsWeights:l.meta.vertices.map(v=>hipsWeight[v])})}hset.add(h.meta.triangle);lset.add(l.meta.triangle);h.meta.vertices.forEach(v=>vset.add(v));if(examples.length<5)examples.push({hair:h.meta,leg:l.meta,region:primary?'primary-leg':'mixed-hip-leg-boundary',targetLegWeights:l.meta.vertices.map(v=>legWeight[v]),targetPositions:l.meta.vertices.map(v=>ps[v].toArray()),hairPositions:h.meta.vertices.map(i=>hair[i].toArray().map(x=>+x.toFixed(6)))})}
  const proxyExamples=[...vset].slice(0,60).map(i=>{const {mesh}=f.meshes.Hair;const ids=mesh.geometry.attributes.skinIndex,weights=mesh.geometry.attributes.skinWeight;const influences=[];for(let k=0;k<4;k++){const weight=weights.array[i*4+k];if(weight<=.001)continue;const bone=mesh.skeleton.bones[ids.array[i*4+k]],joint=[...f.manager.joints].find(j=>j.bone===bone);let axisDistanceMm=null,axisTransverseMm=null;if(joint){const a=bone.getWorldPosition(new THREE.Vector3()),b=joint._currentTail;const line=new THREE.Line3(a,b);axisDistanceMm=line.closestPointToPoint(hair[i],true,new THREE.Vector3()).distanceTo(hair[i])*1000/scale;axisTransverseMm=line.closestPointToPoint(hair[i],false,new THREE.Vector3()).distanceTo(hair[i])*1000/scale}influences.push({bone:bone.name,weight,axisDistanceMm,axisTransverseMm})}return {vertex:i,influences}});
  result[name]={legTriangles:lt.length,primaryLegTriangles:name==='Body'?lt.filter(t=>t.meta.vertices.every(v=>legWeight[v]>.8)).length:lt.length,intersectionPairs:pairs,intersectedTargetTriangleIds:[...lset].sort((a,b)=>a-b),primaryLegIntersectionPairs:primaryPairs,mixedHipLegBoundaryIntersectionPairs:mixedBoundaryPairs,hipsDominantBoundaryIntersectionPairs:mixedBoundaryPairsDetail.filter(d=>d.targetHipsWeights.every(w=>w>=.8)).length,unclassifiedBoundaryIntersectionPairs:mixedBoundaryPairsDetail.filter(d=>!d.targetHipsWeights.every(w=>w>=.8)).length,mixedBoundaryPairsDetail,hairTriangles:hset.size,legIntersectedTriangles:lset.size,hairVertices:vset.size,examples,proxyExamples};
 }
 const allCols=[...f.manager.colliders],legCols=allCols.filter(c=>legNames.has(c.parent?.name));
 const pointBounds={}; for(const name of ['Hair','Body','Stockings']){const box=new THREE.Box3().setFromPoints(name==='Hair'?hair:f.points(name));pointBounds[name]={min:box.min.toArray(),max:box.max.toArray()}}
 const hairBackTails=[...f.manager.joints].filter(j=>/^HairBack/.test(j.bone.name)).map(j=>({name:j.bone.name,tail:j._currentTail.toArray(),hitRadius:j.settings.hitRadius,stiffness:j.settings.stiffness,gravity:j.settings.gravityPower,restChild:j._initialLocalChildPosition.toArray(),child:j.child?.position.toArray()}));
 let referencedLeg=0,unreferencedOverlap=0,worst=0;const offending=[];
 for(const j of f.manager.joints)if(/^HairBack/.test(j.bone.name)){
  const pt=j._currentTail.clone(); const refs=new Set(j.colliderGroups.flatMap(g=>g.colliders));if([...refs].some(c=>legNames.has(c.parent?.name)))referencedLeg++;
  for(const c of legCols){const dist=c.shape.calculateCollision(c.colliderMatrix,pt,j.settings.hitRadius,new THREE.Vector3());if(dist<0&&!refs.has(c)){unreferencedOverlap++;worst=Math.min(worst,dist);if(offending.length<5)offending.push({bone:j.bone.name,parent:c.parent.name,type:c.shape.type,signedSeparationMm:dist*1000/scale})}}
 }
 const pos=n=>f.nodes.find(v=>v.name===n).getWorldPosition(new THREE.Vector3()).toArray();
 return {clip:f.rig.currentClip,time:f.rig.currentAction?.time,scale,hipsY:hip,allHairTriangles:ht.length,pointBounds,hairBackTails,surface:result,solver:{referencedLegHairBackJoints:referencedLeg,unreferencedLegSphereOverlaps:unreferencedOverlap,worstSignedSphereSeparationMm:worst*1000/scale,offending},pose:{leftShoulder:pos('UpperArm_l'),leftElbow:pos('LowerArm_l'),leftWrist:pos('Hand_l'),rightShoulder:pos('UpperArm_r'),rightElbow:pos('LowerArm_r'),rightWrist:pos('Hand_r')}};
}
const results=[];
for(const chibi of (process.argv[9]==='normal'?[false]:[false,true]))for(const variant of (process.argv[5]?[process.argv[5]]:['baseline','references','capsules'])){
 const f=await fixture(chibi,variant);const init=audit(f),samples=[];if(testedAction==='wave')f.rig.play('wave');else f.rig.playClip(testedAction,true);
 const totalFrames=testedAction==='wave'?108:Math.ceil(f.rig.currentAction.getClip().duration*60)+1;
 const frameStride=+(process.argv[10]||(testedAction==='wave'?18:15));
 const motionJoints=[...f.manager.joints].filter(j=>/^Hair/.test(j.bone.name));
 const initialTails=motionJoints.map(j=>j._currentTail.clone());let maxHairTailDisplacement=0;
 for(let i=0;i<totalFrames;i++){f.step();for(let k=0;k<motionJoints.length;k++){const tail=motionJoints[k]._currentTail;if(![tail.x,tail.y,tail.z].every(Number.isFinite))throw new Error('Non-finite Hair spring tail');maxHairTailDisplacement=Math.max(maxHairTailDisplacement,tail.distanceTo(initialTails[k]));}if((i+1)%frameStride===0||i===totalFrames-1)samples.push({frame:i+1,...audit(f)})}
 const stats=xs=>{const s=xs.slice().sort((a,b)=>a-b);return {count:s.length,meanMs:xs.reduce((a,b)=>a+b,0)/xs.length,p50Ms:s[Math.floor(s.length*.5)],p95Ms:s[Math.floor(s.length*.95)],maxMs:s.at(-1)}};
 const entry={chibi,variant,clipDuration:f.rig.currentAction.getClip().duration,scale:1-.62*f.rig.chibi,activeHairJoints:motionJoints.length,maxHairTailDisplacement,timerEvents:f.timerEvents,profile:{update:stats(f.stepTimes),spring:stats(f.springTimes),note:'Timed only update/manager.update; exact surface detection occurs outside this interval; Node CPU, no WebGL or WKWebView.'},idle:init,wave:samples};results.push(entry);console.log(JSON.stringify({chibi,variant,idle:init.surface,frames:samples.map(s=>({frame:s.frame,time:s.time,body:s.surface.Body.intersectionPairs,stockings:s.surface.Stockings.intersectionPairs,solver:s.solver}))}));
}
const report={configuration:{testedAction,variant:process.argv[5]||'all',warmupFrames:240,fps:60,profileOnly:process.env.HAIR_PROFILE_ONLY==='1',surfaceScope:'all-hair/body-any-leg/stockings-all/shoes-all',thighRadius:+(process.argv[6]||.07),shinRadius:+(process.argv[7]||.055),hitRadiusOverride:process.argv[8]||null,frameStride:+(process.argv[10]||15),control:process.argv[11]||'live',sphereSpacing:+(process.argv[12]||.035)},sha256:createHash('sha256').update(assetBuffer).digest('hex'),sourceSha256:createHash('sha256').update(html).digest('hex'),method:'Bundled THREE, real VRM0 importer, real PetRig, real normalized VRMA retargeting, scheduled 1500ms setInitState, real VRMSpringBoneManager, full four skin influences, exact noncoplanar surface triangle intersections (segment-triangle both directions). Surface intersection establishes crossing; it does not label nearest distances as penetration. Diagnostic capsule radii provisional.',results};
await writeFile(process.argv[3]||new URL('hair-diagnostic.json',import.meta.url),JSON.stringify(report,null,2));
