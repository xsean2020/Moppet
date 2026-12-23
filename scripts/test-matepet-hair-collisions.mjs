#!/usr/bin/env node
// Reports staging entry. Deploy with sibling matepet-hair-collision-helper.mjs as its helper.
import { readFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';

const EXPECTED_FRAMES = 795;
const TARGETS = ['Body', 'Stockings', 'Shoes'];

export function parseOptions(args) {
  const options = {
    asset: { type: 'string' }, output: { type: 'string' }, resources: { type: 'string' },
    baseline: { type: 'boolean' }, 'profile-only': { type: 'boolean' }, help: { type: 'boolean' }, scope: { type: 'string', default: 'all' },
  };
  const { values, tokens } = parseArgs({ args, options, strict: true, allowPositionals: false, tokens: true });
  const seen = new Set();
  for (const token of tokens) {
    if (seen.has(token.name)) throw new Error(`Duplicate option --${token.name}`);
    seen.add(token.name);
    if (typeof values[token.name] === 'string' && (!values[token.name].trim() || values[token.name].startsWith('--'))) {
      throw new Error(`--${token.name} requires a path`);
    }
  }
  if (!['all', 'primary-legs'].includes(values.scope)) throw new Error('--scope must be all or primary-legs');
  if (values.baseline && values['profile-only']) throw new Error('--baseline and --profile-only cannot be combined');
  return values;
}

function repositoryRoot() {
  // Works in repo/scripts and in reports staging next to the Cleaner checkout.
  for (let directory = dirname(fileURLToPath(import.meta.url));; directory = dirname(directory)) {
    for (const root of [directory, resolve(directory, 'Cleaner')]) {
      if (existsSync(resolve(root, 'Sources/Moppet/Pet/Resources/mate-pet.html'))) return root;
    }
    if (directory === dirname(directory)) throw new Error('Cannot locate repository; provide --resources');
  }
}

export function assessReport(report, { baseline = false, profileOnly = false, scope = 'all' } = {}) {
  const errors = [];
  if (!['all', 'primary-legs'].includes(scope)) errors.push('Invalid scope');
  const configuration = report.configuration ?? {};
  if (configuration.testedAction !== 'idle_02' || configuration.frameStride !== 1) errors.push('Expected idle_02 at every frame');
  if (configuration.warmupFrames !== 240 || configuration.fps !== 60) errors.push('Expected 240 warmup frames at 60Hz');
  if (configuration.profileOnly !== profileOnly) errors.push('Report profile mode does not match invocation');
  if (configuration.control !== 'live' || configuration.variant !== 'baseline' || configuration.hitRadiusOverride !== null) errors.push('Expected unmodified live asset fixture');
  if (configuration.surfaceScope !== 'all-hair/body-any-leg/stockings-all/shoes-all') errors.push('Missing broadened surface scope');
  const results = Array.isArray(report.results) ? report.results : [];
  if (results.length !== 2 || results.filter(r => r.chibi === false).length !== 1 || results.filter(r => r.chibi === true).length !== 1) errors.push('Expected exactly one normal result and one chibi result');
  const summaries = results.map(result => {
    const mode = result.chibi === true ? 'chibi' : result.chibi === false ? 'normal' : 'invalid';
    const samples = Array.isArray(result.wave) ? result.wave : [];
    if (samples.length !== EXPECTED_FRAMES || samples.some((sample, index) => sample.frame !== index + 1)) errors.push(`${mode}: expected consecutive frames 1..795`);
    const timerEvents = Array.isArray(result.timerEvents) ? result.timerEvents : [];
    if (!timerEvents.some(event => event.frame === 90 && event.scheduledMs === 1500 && Math.abs(event.executedMs - 1500) < 1e-6 && /delayed setInitState/.test(event.callback ?? ''))) errors.push(`${mode}: missing real delayed reseed at frame 90 / 1500ms`);
    if (result.profile?.update?.count !== 1035 || result.profile?.spring?.count !== 1035) errors.push(`${mode}: expected 1035 real update and spring calls`);
    if (!Number.isFinite(result.scale) || Math.abs(result.scale - (result.chibi ? .38 : 1)) > 1e-6) errors.push(`${mode}: wrong model scale`);
    if (!(result.activeHairJoints > 0) || !(result.maxHairTailDisplacement > 1e-5)) errors.push(`${mode}: no active Hair motion`);
    if (!Number.isFinite(result.clipDuration) || Math.abs(result.clipDuration - 13.232999801635742) > 1e-5) errors.push(`${mode}: unexpected idle_02 clip duration`);
    let generalCrossingFrames = 0, primaryCrossingFrames = 0, boundaryCrossingFrames = 0, unclassifiedPairs = 0, hipsDominantPairs = 0;
    const allBodyIds = new Set();
    const boundaryDetails = [];
    const targetTriangles = { Body: 4759, Stockings: 1752, Shoes: 2982 };
    for (const sample of samples) {
      const expectedTime = (sample.frame / 60) % result.clipDuration;
      if (sample.clip !== 'idle_02' || !Number.isFinite(sample.time) || Math.abs(sample.time - expectedTime) > 1e-6) errors.push(`${mode}: invalid clip/time at frame ${sample.frame}`);
      if (profileOnly) {
        if (sample.profileOnly !== true || TARGETS.some(name => sample.surface?.[name]?.intersectionPairs !== null)) errors.push(`${mode}: invalid profile-only surface result`);
        continue;
      }
      if (sample.allHairTriangles !== 15477) errors.push(`${mode}: expected 15477 Hair triangles`);
      let general = false, primary = false, boundary = false;
      for (const name of TARGETS) {
        const surface = sample.surface?.[name];
        if (!surface || !Number.isInteger(surface.intersectionPairs) || surface.intersectionPairs < 0 || surface.legTriangles !== targetTriangles[name]) { errors.push(`${mode}: invalid ${name} surface at frame ${sample.frame}`); continue; }
        const p = surface.primaryLegIntersectionPairs, b = surface.mixedHipLegBoundaryIntersectionPairs;
        if (!Number.isInteger(p) || p < 0 || !Number.isInteger(b) || b < 0 || p + b !== surface.intersectionPairs || (name !== 'Body' && b !== 0)) errors.push(`${mode}: invalid regional counts at frame ${sample.frame}`);
        if (surface.primaryLegTriangles !== (name === 'Body' ? 4291 : targetTriangles[name])) errors.push(`${mode}: unexpected primary triangle coverage`);
        if (name === 'Body') {
          if (!Array.isArray(surface.intersectedTargetTriangleIds)) errors.push(`${mode}: missing full Body triangle IDs`);
          else surface.intersectedTargetTriangleIds.forEach(id => allBodyIds.add(id));
          if (!Number.isInteger(surface.hipsDominantBoundaryIntersectionPairs) || !Number.isInteger(surface.unclassifiedBoundaryIntersectionPairs) || surface.hipsDominantBoundaryIntersectionPairs + surface.unclassifiedBoundaryIntersectionPairs !== b) errors.push(`${mode}: invalid boundary classification`);
          else { hipsDominantPairs += surface.hipsDominantBoundaryIntersectionPairs; unclassifiedPairs += surface.unclassifiedBoundaryIntersectionPairs; }
        }
        general ||= surface.intersectionPairs > 0; primary ||= p > 0; boundary ||= b > 0;
        if (b > 0) {
          const details = surface.mixedBoundaryPairsDetail;
          if (!Array.isArray(details) || details.length !== b) errors.push(`${mode}: missing boundary triangle evidence`);
          else boundaryDetails.push({ frame: sample.frame, mesh: name, pairs: b, triangles: details });
        }
      }
      if (general) generalCrossingFrames++;
      if (primary) primaryCrossingFrames++;
      if (boundary) boundaryCrossingFrames++;
    }
    const crossingFrames = scope === 'primary-legs' ? primaryCrossingFrames : generalCrossingFrames;
    if (!profileOnly && (baseline ? crossingFrames === 0 : crossingFrames !== 0)) errors.push(`${mode}: ${baseline ? 'baseline must reproduce crossings' : 'candidate must have zero crossing frames'} in ${scope} (observed ${crossingFrames})`);
    return { mode, chibi: result.chibi, frames: samples.length, crossingFrames: profileOnly ? null : crossingFrames,
      generalCrossingFrames: profileOnly ? null : generalCrossingFrames, primaryCrossingFrames: profileOnly ? null : primaryCrossingFrames,
      mixedHipBoundaryCrossingFrames: profileOnly ? null : boundaryCrossingFrames,
      residualStatus: profileOnly ? 'NOT_MEASURED' : boundaryCrossingFrames ? 'MIXED_HIP_LEG_BOUNDARY_CROSSINGS_UNVERIFIED_VISIBILITY' : 'NONE',
      generalScopeStatus: profileOnly ? 'NOT_MEASURED' : generalCrossingFrames ? 'FAIL' : 'PASS',
      residualNote: boundaryCrossingFrames ? 'General all scope still has real hip/upper-leg mixed-weight surface crossings. Clothing coverage was sampled separately and does not establish visibility for every crossing or view.' : null,
      hipsDominantBoundaryPairs: profileOnly ? null : hipsDominantPairs, unclassifiedBoundaryPairs: profileOnly ? null : unclassifiedPairs,
      intersectedBodyTriangleIds: [...allBodyIds].sort((a,b) => a-b),
      boundaryDetails, timerEvents, activeHairJoints: result.activeHairJoints, maxHairTailDisplacement: result.maxHairTailDisplacement, profile: result.profile };
  });
  return { status: errors.length ? 'FAIL' : profileOnly ? 'PROFILE_ONLY' : 'PASS', scope, baseline, profileOnly, errors, results: summaries };
}

async function main() {
  const options = parseOptions(process.argv.slice(2));
  if (options.help) {
    console.log('test-matepet-hair-collisions.mjs [--asset <vrm>] [--output <json>] [--resources <dir>] [--baseline | --profile-only] [--scope all|primary-legs]\nRuns idle01 warmup 240 frames, real frame90 reseed, then idle02 frames 1..795 at 60Hz in normal and chibi. Always measures all Hair vs Body any-leg, all Stockings and Shoes. Each mode independently reproduces crossings (--baseline) or has zero crossing frames (default). Default scope all includes every measured crossing; explicit primary-legs gates Body triangles with all three leg weights >0.8 and all Stockings/Shoes, while still reporting general crossings and mixed hip/upper-leg residuals. --profile-only measures updates without a collision verdict; status PROFILE_ONLY.');
    return;
  }
  const resources = options.resources ? resolve(options.resources) : resolve(repositoryRoot(), 'Sources/Moppet/Pet/Resources');
  const asset = resolve(options.asset ?? resolve(resources, 'Zome.vrm'));
  const output = options.output ? resolve(options.output) : fileURLToPath(new URL('targeted-hair-regression.json', import.meta.url));
  const profileOnly = options['profile-only'] === true;
  process.env.HAIR_ASSET_PATH = asset;
  // Explicitly clear inherited profile state so a collision run cannot skip geometry.
  if (profileOnly) process.env.HAIR_PROFILE_ONLY = '1';
  else delete process.env.HAIR_PROFILE_ONLY;
  process.argv = [process.argv[0], process.argv[1], resources, output, 'idle_02', 'baseline', '', '', '', '', '1'];
  await import('./matepet-hair-collision-helper.mjs');
  const report = JSON.parse(await readFile(output, 'utf8'));
  const verdict = assessReport(report, { baseline: options.baseline === true, profileOnly, scope: options.scope });
  console.log(JSON.stringify({ ...verdict, asset, sha256: report.sha256, report: output }, null, 2));
  if (verdict.status === 'FAIL') process.exitCode = 1;
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  try { await main(); } catch (error) { console.error(JSON.stringify({ status: 'FAIL', error: error.message })); process.exitCode = 1; }
}
