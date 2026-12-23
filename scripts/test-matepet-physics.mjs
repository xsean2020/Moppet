#!/usr/bin/env node
// Run: node scripts/test-matepet-physics.mjs [--source /absolute/path/mate-pet.html]
// Exercises the actual extracted PetRig against the bundled THREE/spring APIs.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { registerHooks } from 'node:module';
import { fileURLToPath } from 'node:url';

const resources = new URL('../Sources/Moppet/Pet/Resources/', import.meta.url);
registerHooks({
  resolve(specifier, context, nextResolve) {
    return nextResolve(specifier === 'three'
      ? new URL('vendor/three.module.js', resources).href : specifier, context);
  },
});
const THREE = await import(new URL('vendor/three.module.js', resources));
const {
  VRMSpringBoneManager, VRMSpringBoneJoint, VRMSpringBoneLoaderPlugin,
  VRMSpringBoneCollider, VRMSpringBoneColliderShapePlane, VRMSpringBoneColliderShapeSphere, VRM, VRMHumanoidLoaderPlugin,
} = await import(new URL('vendor/three-vrm.module.js', resources));
const { VRMAnimationLoaderPlugin, createVRMAnimationClip } = await import(new URL('vendor/three-vrm-animation.module.js', resources));
const sourceIndex = process.argv.indexOf('--source');
const sourcePath = sourceIndex < 0
  ? new URL('mate-pet.html', resources) : process.argv[sourceIndex + 1];
assert.ok(sourcePath, '--source requires a file path');
const html = await readFile(sourcePath, 'utf8');
const start = html.indexOf('const BONE_NAMES = [');
const end = html.indexOf('// Load VRM', start);
assert.ok(start >= 0 && end > start, 'PetRig extraction anchors exist');
const rigSource = html.slice(start, html.lastIndexOf('// ---------------------------------------------------------------------------', end));
const close = (actual, expected, message) => {
  assert.ok(Math.abs(actual - expected) < 1e-8,
    `${message}: expected ${expected}, received ${actual}`);
};
const sameVector = (actual, expected, message) => {
  actual.toArray().forEach((value, index) => close(value, expected.toArray()[index], message));
};
const sameRotation = (actual, expected, message) => {
  close(1 - Math.abs(actual.dot(expected)), 0, message);
};
const worldScale = (object) => {
  const value = object.getWorldScale(new THREE.Vector3());
  return Math.max(Math.abs(value.x), Math.abs(value.y), Math.abs(value.z));
};

function makeRig(vrm, root = new THREE.Group(), options = {}) {
  const scene = new THREE.Scene();
  scene.add(root);
  root.add(vrm.scene);
  scene.updateMatrixWorld(true);
  const timers = [];
  const camera = new THREE.PerspectiveCamera(30, 1, 0.05, 40);
  const window = { innerWidth: 600, innerHeight: 800 };
  const PetRig = new Function('VRMSpringBoneCollider', 'VRMSpringBoneColliderShapePlane', 'THREE', 'avatarRoot', 'scene', 'camera', 'window',
    'setTimeout', 'performance', 'bridge', 'audio', 'burst', 'BAKED_CLIP_NAMES',
    'createVRMAnimationClip', 'shadow', 'spawnParticle', `
    const clamp = (value, min, max) => Math.min(max, Math.max(min, value));
    const lerp = (a, b, t) => a + (b - a) * t;
    const damp = (a, b, lambda, dt) => lerp(a, b, 1 - Math.exp(-lambda * dt));
    const smooth = (t) => t * t * (3 - 2 * t);
    const DEG = Math.PI / 180;
    ${rigSource}
    return PetRig;
  `)(VRMSpringBoneCollider, VRMSpringBoneColliderShapePlane, THREE, root, scene, camera, window,
    (callback, delay) => { timers.push({ callback, delay }); }, options.performance || performance,
    { log() {}, error(error) { throw error; }, ...options.bridge },
    options.audio || new Proxy({}, { get: () => () => {} }), () => {}, options.clipNames || [],
    createVRMAnimationClip, new THREE.Mesh(new THREE.PlaneGeometry(), new THREE.MeshBasicMaterial()), () => {});
  return { rig: new PetRig(vrm), timers };
}

function bone(name, parent, position = [0, 0.15, 0]) {
  const value = new THREE.Bone();
  value.name = name;
  value.position.fromArray(position);
  if (parent) parent.add(value);
  return value;
}

function syntheticFixture({ fallback = false, noManager = false } = {}) {
  const scene = new THREE.Group();
  scene.name = 'Avatar';
  const hips = bone('Hips', scene);
  const head = bone('Head', hips, [0, 0.8, 0]);
  head.scale.set(1.1, 0.95, 1.2);
  const hair = bone('HairBack_A1', head);
  hair.scale.set(0.9, 1.05, 1.15);
  const hairChild = bone('HairBack_A2', hair);
  const orphanHair = bone('HairDetached_A1', null);
  const skirt = bone('Skirt_A1', hips);
  skirt.quaternion.setFromEuler(new THREE.Euler(0.1, -0.15, 0.2));
  const skirtChild = bone('Skirt_A2', skirt);
  const sleeve = bone('Sleeve_A1_l', hips);
  const sleeveChild = bone('Sleeve_A2_l', sleeve);
  const accessory = bone('Accessory', hips);
  const wing = bone('Wing_A1_l', hips);
  const collider = new VRMSpringBoneCollider(new VRMSpringBoneColliderShapeSphere({
    radius: 0.08, offset: new THREE.Vector3(3, 0, 0),
  }));
  const headCollider = new VRMSpringBoneCollider(new VRMSpringBoneColliderShapeSphere({
    radius: 0.04, offset: new THREE.Vector3(3, 0, 0),
  }));
  hips.add(collider);
  head.add(headCollider);
  const group = { colliders: [collider, headCollider, collider] };
  const manager = new VRMSpringBoneManager();
  const joint = (node, child = null) => {
    const value = new VRMSpringBoneJoint(node, child,
      { stiffness: 0.7, hitRadius: 0.025, gravityPower: 0, dragForce: 0.5 }, [group, group]);
    manager.addJoint(value);
    return value;
  };
  const skirtJoint = joint(skirt, skirtChild);
  const skirtChildJoint = joint(skirtChild);
  const sleeveJoint = joint(sleeve, sleeveChild);
  const accessoryJoint = joint(accessory);
  const wingJoint = joint(wing);
  if (!fallback) {
    joint(hair, hairChild);
    joint(hairChild);
    joint(orphanHair);
  }
  scene.updateMatrixWorld(true);
  manager.setInitState();
  const raw = { hips, head };
  const vrm = {
    scene, humanoid: {
      getRawBoneNode: (name) => raw[name] || null,
      getNormalizedBoneNode: () => null,
    },
    springBoneManager: noManager ? null : manager,
  };
  const root = new THREE.Group();
  root.scale.set(-1.3, 1.1, 0.85);
  const result = makeRig(vrm, root);
  return { ...result, vrm, manager, root, head, hair, hairChild, orphanHair,
    skirt, skirtJoint, skirtChildJoint, sleeveJoint, accessoryJoint, wingJoint,
    collider, headCollider };
}

function checkRegistry(manager, expected, label) {
  assert.deepEqual(new Set(manager.joints), new Set(expected), `${label}: active joint identities`);
  for (const [node, entries] of manager._objectSpringBonesMap) {
    assert.deepEqual(new Set(entries), new Set([...expected].filter((joint) => joint.bone === node)),
      `${label}: per-bone registry ${node.name}`);
  }
  manager.update(0); // Rebuild/verify dependency ordering without advancing simulation.
  assert.equal(manager._sortedJoints.length, manager.joints.size, `${label}: sorted registry size`);
  assert.equal(new Set(manager._sortedJoints).size, manager.joints.size, `${label}: no duplicate sorted joints`);
}

function setMix(rig, mix) {
  rig.chibi = mix;
  rig.chibiTarget = mix;
  rig.applyChibi(0);
}

const fixture = syntheticFixture();
const { rig, root, head, hair, hairChild, orphanHair, manager, skirtJoint, skirtChildJoint } = fixture;
const active = new Set(manager.joints);
assert.ok(rig.colliderShapes.length > 0, 'nested group traversal captures real colliders');
assert.equal(rig.colliderShapes.length, 2, 'shared groups and repeated colliders are deduplicated by identity');
assert.deepEqual(new Set(rig.hairRootBones), new Set([hair, orphanHair]), 'only Hair chain roots qualify, including a parentless root');
assert.ok(!rig.hairRootBones.includes(fixture.sleeveJoint.bone), 'non-Hair sibling is never a hair root');
assert.ok(!rig.hairRootBones.includes(hairChild), 'Hair descendants are not compensated twice');
const scales = [root, head, hair, hairChild].map((node) => node.scale.clone());
const radii = rig.colliderShapes.map((entry) => entry.shape.radius);
const initialWorldScales = rig.colliderShapes.map((entry) => worldScale(entry.collider));
const springValues = rig.springSettings.map((entry) => ({
  stiffness: entry.settings.stiffness, hitRadius: entry.settings.hitRadius,
  gravityPower: entry.settings.gravityPower, world: worldScale(entry.bone),
}));
setMix(rig, 0);
[root, head, hair, hairChild].forEach((node, index) => sameVector(node.scale, scales[index], 'normal preserves authored scale'));
rig.colliderShapes.forEach((entry, index) => close(entry.shape.radius, radii[index], 'normal preserves authored radius'));
rig.springSettings.forEach((entry, index) => {
  for (const key of ['stiffness', 'hitRadius', 'gravityPower']) close(entry.settings[key], springValues[index][key], `normal preserves authored ${key}`);
});

// Reset must recover the latest initialized rest rotation, not a transient
// collision pose or a hard-coded identity rotation.
const settled = new THREE.Quaternion().setFromEuler(new THREE.Euler(0.27, 0.06, -0.2));
fixture.skirt.quaternion.copy(settled);
fixture.skirt.updateMatrix();
manager.setInitState();
fixture.skirt.quaternion.setFromEuler(new THREE.Euler(1.1, -0.8, 0.5));
fixture.skirt.updateMatrix();
setMix(rig, 1);
assert.equal(rig.skirtFrozen, true);
sameRotation(fixture.skirt.quaternion, settled, 'freeze resets to latest initialized rest pose');
const frozen = new Set([skirtJoint, skirtChildJoint]);
const unfrozen = new Set([...active].filter((joint) => !frozen.has(joint)));
checkRegistry(manager, unfrozen, 'frozen');
assert.ok(manager.joints.has(fixture.sleeveJoint), 'sleeve remains simulated');
assert.ok(!rig.frozenSkirtJoints.some((entry) => /^Wing/.test(entry.joint.bone.name)), 'freeze never owns Wing joints');
sameVector(root.scale, scales[0].clone().multiplyScalar(0.38), 'chibi multiplies root rest scale');
sameVector(head.scale, scales[1].clone().multiplyScalar(2.15), 'chibi multiplies head rest scale');
sameVector(hair.scale, scales[2].clone().multiplyScalar(0.95), 'chibi narrows the hair volume (0.95 scale + 0.62 radial offset) while the cap still covers the skull');
// 发尾只靠「第一个子节点」的等比 scale 收短：整段发尾跟着缩，蒙皮不失真。
// 旧实现把发根本身缩到 1/headScale，发帽跟着变小，放大后的头骨会露出来。
assert.deepEqual(rig.hairCutNodes.map((entry) => entry.node), [hairChild],
  'only the first Hair child of each chain carries the tail shrink');
sameVector(hairChild.scale, scales[3].clone().multiplyScalar(Math.sqrt(0.55)), 'chibi shrinks the hair tail across two levels');
rig.colliderShapes.forEach((entry, index) => {
  const ratio = worldScale(entry.collider) / initialWorldScales[index];
  close(entry.shape.radius, radii[index] * ratio, 'collider follows its actual positive world scale');
  assert.ok(entry.shape.radius > 0, 'mirrored root never makes radius negative');
  assert.equal(entry.baseRadius, radii[index], 'original radius is stored on the capture entry');
});
rig.springSettings.forEach((entry, index) => {
  const ratio = worldScale(entry.bone) / springValues[index].world;
  for (const key of ['stiffness', 'hitRadius', 'gravityPower']) {
    close(entry.settings[key], springValues[index][key] * ratio, `${key} follows actual bone scale`);
  }
});
const scaledRadii = rig.colliderShapes.map((entry) => entry.shape.radius);
for (let i = 0; i < 4; i++) setMix(rig, 1);
rig.colliderShapes.forEach((entry, index) => close(entry.shape.radius, scaledRadii[index], 'repeated chibi does not recapture scaled radius'));

// Initialization/reset must still include frozen joints. A later reseed's
// timing/policy is unchanged; its existing callback now visits owned skirts.
await rig.loadBakedClips(fixture.vrm, {});
const delayedReseed = fixture.timers.find(({ delay }) => delay === 1500);
assert.ok(delayedReseed, 'existing delayed reseed still scheduled at 1500ms');
const newRest = new THREE.Quaternion().setFromEuler(new THREE.Euler(0.19, -0.05, 0.13));
fixture.skirt.quaternion.copy(newRest);
fixture.skirt.updateMatrix();
delayedReseed.callback();
checkRegistry(manager, unfrozen, 'after reseed while frozen');
sameRotation(skirtJoint._initialLocalRotation, newRest, 'delayed reseed includes frozen skirt');
fixture.skirt.quaternion.identity();
fixture.skirt.updateMatrix();
rig.resetSpringBones();
sameRotation(fixture.skirt.quaternion, newRest, 'reset reaches frozen skirt');
checkRegistry(manager, unfrozen, 'after reset while frozen');
assert.throws(() => rig.withSkirtSprings(() => { throw new Error('expected callback failure'); }), /expected callback failure/);
checkRegistry(manager, unfrozen, 'temporary ownership cleans up after exception');

// If another owner has re-added a frozen joint, a reset must not delete it.
manager.addJoint(skirtJoint);
rig.resetSpringBones();
checkRegistry(manager, new Set([...unfrozen, skirtJoint]), 'externally re-added joint remains managed');
setMix(rig, 0);
checkRegistry(manager, active, 'thawed');
sameRotation(fixture.skirt.quaternion, newRest, 'thaw preserves latest seeded rest rotation');
for (let i = 0; i < 8; i++) {
  setMix(rig, 1);
  checkRegistry(manager, unfrozen, `repeat ${i} frozen`);
  setMix(rig, 0);
  checkRegistry(manager, active, `repeat ${i} thawed`);
}
[root, head, hair, hairChild].forEach((node, index) => sameVector(node.scale, scales[index], 'toggle restores authored scale'));
rig.colliderShapes.forEach((entry, index) => close(entry.shape.radius, radii[index], 'toggle restores original radius'));
rig.springSettings.forEach((entry, index) => {
  // The deliberately nonuniform parent can change the longest world axis
  // when the test reseeds a different rest rotation. Preserve that actual
  // world-scale change rather than assuming every restored ratio equals 1.
  const ratio = worldScale(entry.bone) / springValues[index].world;
  for (const key of ['stiffness', 'hitRadius', 'gravityPower']) close(entry.settings[key], springValues[index][key] * ratio, `toggle restores scale-relative ${key}`);
});
// Morphing frames repeatedly reset active and frozen joints; reversals must
// still return exactly the same owned registry without stale tail velocity.
for (const target of [1, 0, 1, 0]) {
  rig.setChibi(target === 1, true);
  for (let i = 0; i < 100; i++) rig.applyChibi(1 / 60);
  assert.equal(rig.skirtFrozen, target === 1, 'gradual transition reaches correct freeze state');
  assert.equal(rig.springResetPending, false, 'gradual transition finishes pending reset');
  checkRegistry(manager, target === 1 ? unfrozen : active, 'gradual transition registry');
}
setMix(rig, 0);
// Probe radius caps remain separate from the immutable authored baseline.
const capped = rig.colliderShapes[0];
capped.radiusCap = capped.baseRadius / 2;
setMix(rig, 1);
close(capped.shape.radius, capped.baseRadius / 2 * worldScale(capped.collider) / capped.baseWorldScale, 'probe cap scales without mutating baseline');
assert.equal(capped.baseRadius, radii[0], 'probe cap leaves original radius intact');
delete capped.radiusCap;
setMix(rig, 0);
close(capped.shape.radius, radii[0], 'removing probe cap restores original radius');
// A skirt joint removed before freezing belongs to another owner, not this rig.
manager.deleteJoint(skirtChildJoint);
const externallyReduced = new Set(manager.joints);
setMix(rig, 1);
setMix(rig, 0);
checkRegistry(manager, externallyReduced, 'unmanaged skirt is not resurrected');
const fallback = syntheticFixture({ fallback: true });
assert.deepEqual(fallback.rig.hairRootBones, [fallback.hair], 'fallback resolves with vrm, without an undefined v');
const noManager = syntheticFixture({ noManager: true });
setMix(noManager.rig, 1);
setMix(noManager.rig, 0);
sameVector(noManager.root.scale, new THREE.Vector3(-1.3, 1.1, 0.85), 'avatar without spring manager toggles safely');

// Use the real bundled model's hierarchy and VRM metadata through the actual
// vendored importer. Mesh/texture parsing is deliberately unnecessary here.
const asset = await readFile(new URL('Zome.vrm', resources));
assert.equal(asset.readUInt32LE(0), 0x46546c67, 'Zome is a binary glTF');
const jsonLength = asset.readUInt32LE(12);
const json = JSON.parse(asset.subarray(20, 20 + jsonLength).toString());
const nodes = json.nodes.map((entry) => {
  const node = new THREE.Bone();
  node.name = entry.name || '';
  if (entry.matrix) {
    node.matrix.fromArray(entry.matrix);
    node.matrix.decompose(node.position, node.quaternion, node.scale);
  } else {
    if (entry.translation) node.position.fromArray(entry.translation);
    if (entry.rotation) node.quaternion.fromArray(entry.rotation);
    if (entry.scale) node.scale.fromArray(entry.scale);
  }
  return node;
});
json.nodes.forEach((entry, index) => (entry.children || []).forEach((child) => nodes[index].add(nodes[child])));
const modelScene = new THREE.Group();
for (const index of json.scenes[json.scene || 0].nodes) modelScene.add(nodes[index]);
const gltf = { scene: modelScene, parser: { json, getDependencies: async () => nodes }, userData: {} };
const plugin = new VRMSpringBoneLoaderPlugin(gltf.parser);
await plugin.afterRoot(gltf);
const assetManager = gltf.userData.vrmSpringBoneManager;
assert.ok(assetManager && assetManager.joints.size > 0, 'real asset spring manager imports');
const humanBones = new Map(json.extensions.VRM.humanoid.humanBones.map(({ bone, node }) => [bone, nodes[node]]));
const assetRig = makeRig({
  scene: modelScene, springBoneManager: assetManager,
  humanoid: { getRawBoneNode: (name) => humanBones.get(name) || null, getNormalizedBoneNode: () => null },
}).rig;
assert.ok(assetRig.colliderShapes.length > 0, 'actual Zome captures nonempty collider list');
assert.equal(new Set(assetRig.colliderShapes.map(({ collider }) => collider)).size, assetRig.colliderShapes.length, 'actual Zome collider identities unique');
assert.ok(assetRig.hairRootBones.length > 0, 'actual Zome has detected hair roots');
assert.ok(assetRig.hairRootBones.every((node) => /^Hair/.test(node.name) && !/^Hair/.test(node.parent?.name || '')), 'actual Zome roots satisfy Hair predicate');
// Check the production VRM's shared group arrays and solver order.
const backGuards = new Set();
for (const joint of assetManager.joints) {
  const guards = joint.colliderGroups.flatMap(group => group.colliders)
    .filter(c => c.name.startsWith('BackHairGuard'));
  const level = /^HairBack_[A-K]([1-6])$/.exec(joint.bone.name)?.[1];
  assert.equal(guards.length, level ? 1 : 0, joint.bone.name + ': isolated back boundary');
  if (!level) continue;
  const guard = guards[0];
  assert.equal(joint.colliderGroups.at(-1).colliders[0], guard);
  assert.equal(guard.parent, humanBones.get(+level <= 2 ? 'chest' : 'hips'));
  assert.equal(guard.shape.type, 'plane');
  backGuards.add(guard);
}
assert.equal(backGuards.size, 6, 'one shared guard per protected level');
// The importer already sorted the dependencies before PetRig attached
// these colliders. Verify their matrices follow a turn, not just their parents.
const chestBone = humanBones.get('chest');
const chestRest = chestBone.quaternion.clone();
for (const angle of [0.68, -0.45, 0]) {
  chestBone.quaternion.copy(chestRest);
  chestBone.rotateY(angle);
  chestBone.updateMatrix();
  assetManager.update(1 / 60);
  for (const guard of backGuards) {
    const expected = guard.shape.offset.clone().applyMatrix4(guard.parent.matrixWorld);
    sameVector(new THREE.Vector3().setFromMatrixPosition(guard.colliderMatrix), expected,
      guard.name + ': collision plane follows the animated skeleton');
  }
}
assetRig.resetSpringBones();
const assetActive = new Set(assetManager.joints);
const assetSkirt = new Set([...assetActive].filter((joint) => /^Skirt/.test(joint.bone.name)));
assert.ok(assetSkirt.size > 0, 'actual Zome contains skirt joints');
const assetOther = new Set([...assetActive].filter((joint) => !assetSkirt.has(joint)));
const assetBaseRadii = assetRig.colliderShapes.map(({ shape }) => shape.radius);
const assetBaseScales = assetRig.colliderShapes.map(({ collider }) => worldScale(collider));
for (let i = 0; i < 6; i++) {
  setMix(assetRig, 1);
  checkRegistry(assetManager, assetOther, `asset ${i} frozen`);
  assetRig.colliderShapes.forEach((entry, index) => close(entry.shape.radius,
    assetBaseRadii[index] * worldScale(entry.collider) / assetBaseScales[index], 'actual Zome collider scale'));
  assetRig.resetSpringBones();
  checkRegistry(assetManager, assetOther, `asset ${i} frozen reset`);
  setMix(assetRig, 0);
  checkRegistry(assetManager, assetActive, `asset ${i} thawed`);
  assetRig.colliderShapes.forEach((entry, index) => close(entry.shape.radius, assetBaseRadii[index], 'actual Zome original radius restored'));
}
// Motion regression uses real normalized retargeting and the sleeve's four skin
// influences, never renderer-cached skeleton.boneMatrices. Mesh textures are not
// relevant to continuity, so no WebGL or image decoding is required.
function decodeGLTF(buffer) {
  if (buffer.readUInt32LE(0) !== 0x46546c67) {
    const json = JSON.parse(buffer.toString());
    return { json, blob: Buffer.from(json.buffers[0].uri.split(',')[1], 'base64') };
  }
  const length = buffer.readUInt32LE(12);
  return { json: JSON.parse(buffer.subarray(20, 20 + length)), blob: buffer.subarray(28 + length) };
}
function accessor(asset, index) {
  const value = asset.json.accessors[index];
  const view = asset.json.bufferViews[value.bufferView];
  const width = { SCALAR: 1, VEC3: 3, VEC4: 4, MAT4: 16 }[value.type];
  const [bytes, read] = { 5121: [1, 'readUInt8'], 5123: [2, 'readUInt16LE'],
    5125: [4, 'readUInt32LE'], 5126: [4, 'readFloatLE'] }[value.componentType];
  return Array.from({ length: value.count }, (_, i) => Array.from({ length: width }, (_, k) =>
    asset.blob[read]((view.byteOffset || 0) + (value.byteOffset || 0)
      + i * (view.byteStride || width * bytes) + k * bytes)));
}
function hierarchy(json) {
  const nodes = json.nodes.map((entry) => {
    const node = new THREE.Bone();
    node.name = entry.name || '';
    if (entry.matrix) {
      node.matrix.fromArray(entry.matrix);
      node.matrix.decompose(node.position, node.quaternion, node.scale);
    } else {
      if (entry.translation) node.position.fromArray(entry.translation);
      if (entry.rotation) node.quaternion.fromArray(entry.rotation);
      if (entry.scale) node.scale.fromArray(entry.scale);
    }
    return node;
  });
  json.nodes.forEach((entry, i) => (entry.children || []).forEach((child) => nodes[i].add(nodes[child])));
  const scene = new THREE.Group();
  for (const i of json.scenes[json.scene || 0].nodes) scene.add(nodes[i]);
  scene.updateMatrixWorld(true);
  return { scene, nodes, userData: {}, parser: { json,
    getDependency: async (_type, i) => nodes[i], getDependencies: async () => nodes } };
}
const motionAsset = decodeGLTF(asset);
const drape = motionAsset.json.extensions.VRM.blendShapeMaster.blendShapeGroups
  .find(group => group.name === 'seatedDrape');
assert.ok(drape && !drape.isBinary, 'seated drape must blend continuously');
assert.deepEqual(drape.binds.map(bind => motionAsset.json.meshes[bind.mesh].name).sort(),
  ['ClothesB.baked', 'Skirt_Long.baked'], 'dress and attached embroidery move together');
for (const bind of drape.binds) {
  const mesh = motionAsset.json.meshes[bind.mesh];
  assert.equal(mesh.weights[bind.index], 0, 'standing shape is unchanged');
  const target = mesh.primitives[0].targets[bind.index].POSITION;
  for (const part of mesh.primitives) {
    assert.equal(part.targets[bind.index].POSITION, target, 'trim follows the same correction as its fabric');
  }
  const deltas = accessor(motionAsset, target);
  assert.ok(deltas.every(delta => delta.every(Number.isFinite)));
  assert.ok(deltas.some(delta => delta[1] < -0.06), 'seated cloth extends towards the knees');
}
const clipNames = ['idle_01', 'wave', 'walk_left', 'walk_right', 'thinking', 'sleep', 'happy', 'drag', 'shy',
  'dance_01', 'dance_02', 'dance_03', 'dance_04'];
const motionClips = {};
for (const name of clipNames) {
  const clipAsset = decodeGLTF(await readFile(new URL(`Animations/${name}.vrma`, resources)));
  const gltf = hierarchy(clipAsset.json);
  gltf.animations = clipAsset.json.animations.map((animation) => new THREE.AnimationClip(animation.name, -1,
    animation.channels.map((channel) => {
      const sampler = animation.samplers[channel.sampler];
      const Track = channel.target.path === 'rotation' ? THREE.QuaternionKeyframeTrack : THREE.VectorKeyframeTrack;
      return new Track(`${gltf.nodes[channel.target.node].name}.${channel.target.path === 'rotation' ? 'quaternion' : 'position'}`,
        accessor(clipAsset, sampler.input).flat(), accessor(clipAsset, sampler.output).flat(),
        sampler.interpolation === 'STEP' ? THREE.InterpolateDiscrete : THREE.InterpolateLinear);
    })));
  await new VRMAnimationLoaderPlugin(gltf.parser).afterRoot(gltf);
  motionClips[name] = gltf;
}
async function motionFixture(chibi) {
  const gltf = hierarchy(motionAsset.json);
  await new VRMHumanoidLoaderPlugin(gltf.parser).afterRoot(gltf);
  await new VRMSpringBoneLoaderPlugin(gltf.parser).afterRoot(gltf);
  const vrm = new VRM({ scene: gltf.scene, humanoid: gltf.userData.vrmHumanoid,
    springBoneManager: gltf.userData.vrmSpringBoneManager, meta: { metaVersion: '0' } });
  function skinnedPart(name) {
    const index = motionAsset.json.meshes.findIndex((mesh) => mesh.name === name);
    const nodeIndex = motionAsset.json.nodes.findIndex((node) => node.mesh === index);
    const skin = motionAsset.json.skins[motionAsset.json.nodes[nodeIndex].skin];
    const attributes = motionAsset.json.meshes[index].primitives[0].attributes;
    const geometry = new THREE.BufferGeometry();
    geometry.setAttribute('position', new THREE.Float32BufferAttribute(accessor(motionAsset, attributes.POSITION).flat(), 3));
    geometry.setAttribute('skinIndex', new THREE.Uint16BufferAttribute(accessor(motionAsset, attributes.JOINTS_0).flat(), 4));
    geometry.setAttribute('skinWeight', new THREE.Float32BufferAttribute(accessor(motionAsset, attributes.WEIGHTS_0).flat(), 4));
    const mesh = new THREE.SkinnedMesh(geometry, new THREE.MeshBasicMaterial());
    gltf.nodes[nodeIndex].add(mesh);
    mesh.bind(new THREE.Skeleton(skin.joints.map((i) => gltf.nodes[i]),
      accessor(motionAsset, skin.inverseBindMatrices).map((matrix) => new THREE.Matrix4().fromArray(matrix))), new THREE.Matrix4());
    return mesh;
  }
  const sleeve = skinnedPart('LongSleeve.baked');
  const geometry = sleeve.geometry;
  const boots = skinnedPart('ClothesA.baked.001');
  function soleHeight() {
    const positions = boots.geometry.attributes.position;
    const point = new THREE.Vector3();
    let minY = Infinity;
    for (let i = 0; i < positions.count; i++) {
      boots.applyBoneTransform(i, point.fromBufferAttribute(positions, i)).applyMatrix4(boots.matrixWorld);
      minY = Math.min(minY, point.y);
    }
    return minY / (1 - 0.62 * rig.chibi);
  }
  let now = 0;
  const audioCalls = { danceStart: 0, danceStop: 0 };
  const messages = [];
  const fixture = makeRig(vrm, new THREE.Group(), {
    clipNames, performance: { now: () => now },
    audio: new Proxy({}, { get: (_target, name) => () => {
      if (name in audioCalls) audioCalls[name]++;
    } }),
    bridge: { post: (type) => messages.push(type) },
  });
  const rig = fixture.rig;
  rig.nextGesture = Infinity;
  await rig.loadBakedClips(vrm, { loadAsync: async (path) => motionClips[path.split('/').at(-1).replace('.vrma', '')] });
  if (chibi) rig.setChibi(true, true);
  function step(dt = 1 / 60) {
    now += dt * 1000;
    rig.update(dt, now);
    rig.nextIdleSwitch = Infinity;
    rig.root.updateMatrixWorld(true);
  }
  function points() {
    return Array.from({ length: geometry.attributes.position.count }, (_, i) =>
      sleeve.applyBoneTransform(i, new THREE.Vector3().fromBufferAttribute(geometry.attributes.position, i))
        .applyMatrix4(sleeve.matrixWorld).multiplyScalar(1 / (1 - 0.62 * rig.chibi)));
  }
  for (let i = 0; i < 240; i++) step();
  return { ...fixture, vrm, step, points, audioCalls, messages, soleHeight };
}
const motionResults = [];
for (const chibi of [false, true]) {
  const { rig, vrm, step, points, audioCalls, messages, soleHeight } = await motionFixture(chibi);
  const ground = soleHeight(); // settled idle, before any interruptions
  const move = (before, after) => Math.max(...after.map((point, i) => point.distanceTo(before[i])));
  for (const name of ['wave', 'walk_right', 'idle_01', 'happy', 'drag', 'idle_01']) {
    let previous = points();
    rig.playClip(name, true);
    step(0);
    assert.ok(move(previous, points()) < 1e-6, `${name}: zero-delta switch preserves displayed sleeve pose`);
    let first = 0;
    let peak = 0;
    for (let i = 0; i < 120; i++) {
      step();
      const current = points();
      const distance = move(previous, current);
      if (i === 0) first = distance;
      if (i < 16) peak = Math.max(peak, distance);
      previous = current;
    }
    assert.ok(first < 0.025, `${name}: first-frame sleeve jump ${first}m exceeds 25mm`);
    assert.ok(peak < 0.12, `${name}: transition peak sleeve travel ${peak}m exceeds 120mm`);
    assert.equal(rig.poseTransition, null, `${name}: transition converges`);
    for (const track of rig.bakedClips[name].tracks) {
      const separator = track.name.lastIndexOf('.');
      const node = vrm.scene.getObjectByName(track.name.slice(0, separator));
      const property = track.name.slice(separator + 1);
      if (!node || !['quaternion', 'position'].includes(property)) continue;
      const target = track.createInterpolant().evaluate(rig.currentAction.time);
      if (property === 'quaternion') {
        assert.ok(node.quaternion.clone().normalize().angleTo(new THREE.Quaternion().fromArray(target).normalize()) < 1e-6,
          `${name}: settled ${track.name} exactly matches unblended clip target`);
      } else {
        assert.ok(node.position.distanceTo(new THREE.Vector3().fromArray(target)) < 1e-6,
          `${name}: settled ${track.name} exactly matches unblended clip target`);
      }
    }
    assert.ok([...rig.mixer._actions].filter((action) => action.isRunning()).length <= 1, 'one active clip; no stale fade actions');
    motionResults.push({ chibi, name, firstMm: +(first * 1000).toFixed(2), peakMm: +(peak * 1000).toFixed(2) });
  }
  // The last transition above is drag -> idle. The long locks previously
  // stayed trapped in front of the sleeves even after the pose settled.
  const chest = vrm.humanoid.getRawBoneNode('chest');
  for (const letter of 'ABCDEFGHIJK') {
    const lock = vrm.scene.getObjectByName('HairBack_' + letter + '3');
    const local = chest.worldToLocal(lock.getWorldPosition(new THREE.Vector3()));
    assert.ok(local.z > 0.12, lock.name + ': behind the shoulders after drag, chibi=' + chibi);
  }
  assert.ok(rig.backHairClearance < 0.01, 'turning clearance settles in idle');
  // Interruption and same-clip replay recapture the displayed pose, not either
  // endpoint; missing finger tracks settle to the restored mixer baseline.
  rig.playClip('wave', true);
  for (let i = 0; i < 4; i++) step();
  let before = points();
  rig.playClip('drag', true);
  step(0);
  assert.ok(move(before, points()) < 1e-6, 'interrupted blend preserves the displayed pose');
  for (let i = 0; i < 4; i++) step();
  const partialDrape = rig.seatedDrape;
  assert.ok(partialDrape > 0 && partialDrape < 1, 'the skirt follows the pickup blend');
  before = points();
  rig.playClip('drag', true);
  step(0);
  assert.equal(rig.seatedDrape, partialDrape, 're-grabbing keeps the displayed skirt shape');
  assert.ok(move(before, points()) < 1e-6, 'same clip replay preserves the displayed pose');
  for (let i = 0; i < 20; i++) step();
  before = points();
  rig.stopClip();
  const transition = rig.poseTransition;
  rig.stopClip();
  assert.equal(rig.poseTransition, transition, 'stopClip is idempotent');
  step(0);
  assert.ok(move(before, points()) < 1e-6, 'baked-to-procedural preserves sleeve pose at time zero');
  for (let i = 0; i < 20; i++) step();
  assert.equal(rig.poseTransition, null, 'procedural transition converges');
  before = points();
  rig.playClip('wave', true);
  step(0);
  assert.ok(move(before, points()) < 1e-6, 'procedural-to-baked preserves sleeve pose at time zero');
  for (let i = 0; i < 20; i++) step();
  const finger = vrm.humanoid.getNormalizedBoneNode('rightIndexProximal');
  const fingerTarget = finger.quaternion.clone();
  for (let i = 0; i < 20; i++) step();
  sameRotation(finger.quaternion, fingerTarget, 'partial wave does not repeatedly blend untracked finger bones');
  rig.play('wave');
  assert.equal(rig.mode, 'wave', 'wave establishes an expiring mode');
  for (let i = 0; i < 112; i++) step();
  assert.equal(rig.mode, null, 'wave finishes its mode');
  assert.equal(rig.currentClip, 'idle_01', `wave returns to the state clip (state=${rig.state}, walk=${rig.walkDir}, drag=${rig.dragActive}, ready=${rig.clipsReady})`);
  rig.play('dance');
  assert.equal(audioCalls.danceStart, 1, 'dance starts its audio');
  const dance = rig.currentClip;
  assert.match(dance, /^dance_0[1-4]$/);
  rig.setLook(0.9, 0.6);
  for (let i = 0; i < 45; i++) step();
  assert.ok(rig.bones.head.quaternion.angleTo(rig.danceHeadBase) > 0.05,
    'dance clip follows cursor on top of the authored pose');
  rig.dragBegan();
  rig.dragEnded(0, 0);
  rig.poke('head', 1);
  rig.play('pet');
  assert.equal(rig.currentClip, dance, 'touch feedback does not take over the dance');
  rig.setLook(0.5, 0.5);
  for (let i = 0; i < 60; i++) step();
  assert.ok(rig.bones.head.quaternion.angleTo(rig.danceHeadBase) < 0.002,
    'looking back to center leaves no accumulated head rotation');
  rig.play('wave');
  assert.equal(audioCalls.danceStop, 1, 'wave interruption stops dance audio immediately');
  for (let i = 0; i < 112; i++) step();
  assert.equal(rig.mode, null, 'wave after dance finishes');
  assert.equal(rig.currentClip, 'idle_01', 'wave after dance returns to the state clip');
  assert.equal(audioCalls.danceStop, 1, 'wave completion does not repeat dance cleanup');
  rig.play('dance');
  rig.dragBegan();
  rig.dragMoved(2, 1);
  assert.equal(rig.mode, 'dance', 'pointer jitter preserves dance');
  rig.dragMoved(7, 0);
  assert.equal(audioCalls.danceStop, 2, 'drag cancels dancing audio');
  assert.equal(rig.currentClip, 'drag');
  for (let i = 0; i < 90; i++) {
    step();
    if (i < 20) continue;
    for (const side of ['left', 'right']) {
      // Check the displayed pose after VRMA rest-pose correction. The raw
      // clip's joint angles include a different bind rotation from Zome's.
      const position = bone => vrm.humanoid.getRawBoneNode(side + bone).getWorldPosition(new THREE.Vector3());
      const thigh = position('LowerLeg').sub(position('UpperLeg')).normalize();
      const shin = position('Foot').sub(position('LowerLeg')).normalize();
      assert.ok(thigh.z < -0.5 && thigh.y < -0.45, 'seated drag lifts both knees forward');
      assert.ok(shin.z < -0.45 && shin.y < -0.5, 'both boots hang forward instead of tucking back');
    }
  }
  rig.dragEnded(0, 0);
  assert.equal(rig.currentClip, 'idle_01', 'dropping after a dance restores idle');
  assert.equal(rig.seatedDrape, 1, 'full correction while seated');
  for (let i = 0; i < 16; i++) {
    const previous = rig.seatedDrape;
    step();
    assert.ok(rig.seatedDrape <= previous && previous - rig.seatedDrape < 0.11,
      'the hem settles with the legs on release');
  }
  assert.equal(rig.seatedDrape, 0, 'no correction left on the standing dress');
  rig.play('hide');
  for (let i = 0; i < 6; i++) step();
  rig.play('wave');
  for (let i = 0; i < 112; i++) step();
  assert.equal(rig.mode, null, 'wave after interrupted hide finishes');
  assert.equal(rig.currentClip, 'idle_01', 'wave after interrupted hide returns to the state clip');
  assert.ok(!messages.includes('hideFinished'), 'wave cancels hide instead of completing its window-hide notification');
  for (const direction of [-1, 1]) {
    rig.setWalking(direction);
    assert.equal(rig.currentClip, direction < 0 ? 'walk_left' : 'walk_right');
    for (let frame = 0; frame < 108; frame++) {
      step();
      if (frame >= 18) assert.ok(Math.abs(soleHeight() - ground) < 0.003,
        'the supporting boot should stay within 3 mm of idle ground throughout the stride');
    }
    rig.setWalking(0);
    for (let frame = 0; frame < 20; frame++) step();
  }
  rig.setWalking(1);
  rig.setState('thinking');
  assert.equal(rig.currentClip, 'thinking', 'a question interrupts wander');
  for (let frame = 0; frame < 48; frame++) step();
  const wrist = vrm.humanoid.getRawBoneNode('rightHand');
  const head = vrm.humanoid.getRawBoneNode('head');
  const distance = wrist.getWorldPosition(new THREE.Vector3()).distanceTo(head.getWorldPosition(new THREE.Vector3()));
  assert.ok(distance / (1 - 0.62 * rig.chibi) < 0.21, 'thinking raises a hand to the chin');
  rig.setState('talking');
  assert.equal(rig.currentClip, 'idle_01', 'answer releases the thinking pose');
  rig.setState('sad');
  assert.equal(rig.currentClip, 'shy', 'an error message uses the sad pose');
  for (let frame = 0; frame < rig.bakedClips.shy.duration * 60; frame++) {
    step();
    if (frame < 18 || frame % 6 !== 0) continue;
    for (const side of ['left', 'right']) {
      const position = bone => vrm.humanoid.getRawBoneNode(side + bone).getWorldPosition(new THREE.Vector3());
      const upper = position('LowerArm').sub(position('UpperArm'));
      const lower = position('Hand').sub(position('LowerArm'));
      assert.ok(-upper.y > upper.length() * 0.68, 'sad elbows stay down');
      assert.ok(-lower.y > lower.length() * 0.60, 'sad forearms hang below the elbows');
      const hand = vrm.humanoid.getNormalizedBoneNode(side + 'Hand');
      assert.ok(hand.quaternion.angleTo(new THREE.Quaternion()) < 0.4, 'sad wrists stay relaxed');
    }
  }
  rig.setState('sleeping');
  assert.equal(rig.currentClip, 'sleep');
  for (let frame = 0; frame < 375; frame++) {
    step();
    if (frame >= 48 && frame % 12 === 0) {
      assert.equal(rig.blink, 1, 'eyes stay closed throughout sleep');
      assert.ok(Math.abs(soleHeight() - ground) < 0.003, 'dozing stays grounded');
    }
  }
  rig.setState('idle');
  assert.equal(rig.currentClip, 'idle_01', 'wake returns to idle');
}
console.log(JSON.stringify({
  result: 'PASS', source: sourcePath instanceof URL ? fileURLToPath(sourcePath) : sourcePath,
  threeRevision: THREE.REVISION,
  synthetic: { uniqueColliders: rig.colliderShapes.length, toggles: 8, gradualTransitions: 4,
    fallback: true, mirroredRestScales: true, frozenReseed: true, registryOwnership: true, probeRadiusCap: true },
  motion: motionResults,
  asset: { sha256: createHash('sha256').update(asset).digest('hex'),
    nodes: nodes.length, activeJoints: assetActive.size, skirtJoints: assetSkirt.size,
    uniqueColliders: assetRig.colliderShapes.length, hairRoots: assetRig.hairRootBones.length, toggles: 6 },
}, null, 2));
