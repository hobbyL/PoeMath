// Adapter for the two locally reviewed picture-book art workbenches. It reads
// their original action builders, retaining timings and state transitions.
// It never edits artwork, updates source hashes, or marks art as approved.
import {createHash} from 'node:crypto';
import {existsSync, readFileSync, writeFileSync} from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const [artDirectory, output] = process.argv.slice(2);
if (!artDirectory || !output) {
  console.error('Usage: node tools/export_pet_art_source.mjs ART_ROOT OUTPUT.json');
  process.exit(2);
}
const root = path.resolve(artDirectory);
const companions = path.join(root, 'companions-refined-v2');
const tiger = path.join(root, 'tiger-early-restored');
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const read = file => JSON.parse(readFileSync(file, 'utf8'));
const sandbox = {window: {}};
vm.createContext(sandbox);
const load = file => vm.runInContext(readFileSync(file, 'utf8'), sandbox, {filename: file});
load(path.join(companions, 'action-plan.js'));
load(path.join(tiger, 'tiger-action-plan.js'));
for (const name of ['full-action-atlases-v3.js', 'rest-refinements-v18.js',
  'run-refinement-manifest.js', 'internal-gap-refinements-v19.js']) {
  load(path.join(tiger, name));
}
const w = sandbox.window;
const modelFor = species => species === 'tiger' ? w.TigerActionPlan : w.CompanionActionPlan;
const catalog = read(path.join(companions, 'catalog.json'));
const tigerPins = new Map(read(path.join(tiger, 'snapshot.json')).assets
  .map(item => [item.file, item.sha256]));
const tigerSheets = {...w.PET_ACTION_ATLASES.sheets, ...w.TIGER_REST_REFINEMENTS.sheets,
  'juvenile/adventure/run-refined': {...w.TIGER_RUN_REFINEMENT.sheets.refined,
    frameCount: w.TIGER_RUN_REFINEMENT.sheets.refined.frames},
  ...w.TIGER_GAP_REFINEMENTS.sheets};
const sheets = {};
function addSheet(key, sheet, directory, pin) {
  const file = path.resolve(directory, sheet.atlas);
  const relative = path.relative(root, file).split(path.sep).join('/');
  if (relative.startsWith('../') || path.isAbsolute(relative)) throw new Error('Art outside root');
  if (!pin || sha(readFileSync(file)) !== pin) throw new Error(`Changed reviewed artwork: ${key}`);
  sheets[key] = {path: relative, sha256: pin, frameSize: sheet.frameSize,
    columns: sheet.columns, frameCount: sheet.frameCount};
}
for (const [key, sheet] of Object.entries(catalog.sheets)) {
  addSheet(key, sheet, companions, sheet.sha256);
}
const candidateManifests = [
  path.join(root, 'action-mapping-v2/candidate-sheets.json'),
  path.join(root, 'action-mapping-v3-yawn-candidates/candidate-sheets.json'),
  path.join(root, 'action-mapping-v3-jump-candidates/candidate-sheets.json'),
  path.join(root, 'tiger-quadruped-v1/candidate-sheets.json'),
  path.join(root, 'tiger-directional-v1/candidate-sheets.json'),
].filter(existsSync).map(read);
const actionCandidates = {sheets: Object.assign({}, ...candidateManifests.map(doc => doc.sheets))};
for (const [key, sheet] of Object.entries(actionCandidates.sheets)) {
  addSheet(key, {atlas: sheet.path, frameSize: sheet.frameSize,
    columns: sheet.columns, frameCount: sheet.frameCount}, root, sheet.sha256);
}
for (const [key, sheet] of Object.entries(tigerSheets)) {
  // The original tiger workbench uses identity-relative keys.
  if (!key.startsWith('tiger/')) addSheet(`tiger/${key}`, sheet, tiger, tigerPins.get(sheet.atlas));
}
const identities = {};
const plans = {};
const sitFrames = {
  mouse: /balanced seated posture/i,
  tiger: null,
  rabbit: /sit back onto haunches/i,
  dragon: /fold all four legs beneath the body/i,
  snake: /middle body loosens from a tight S into a broad circle/i,
  horse: /one hind hoof relaxes/i,
  monkey: /sit onto haunches/i,
  rooster: /right foot tucks lightly against body/i,
  dog: /chest lowers, back lengthens in a dog stretch/i,
  cat: /sit with hindquarters on ground/i,
  fox: /sit back on haunches/i,
  lion: /sit back on haunches/i,
  phoenix: /tuck right foot close beneath belly/i,
};
const sitUnavailable = new Set(['ox', 'sheep', 'pig']);
const jumpClips = {
  dragon: [0, 1, 2, 3, 4, 5, 6, 13, 14, 15],
  phoenix: [0, 1, 2, 3, 4, 5, 6, 12, 13, 14, 15],
  rabbit: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15],
  rooster: [0, 9, 10, 11, 12, 13, 14, 15],
};
const normalAliases = {idle: 'idle', greet: 'hello', move: 'move',
  lieDown: 'lie', sleep: 'sleep', wake: 'wake', stand: 'stand',
  expression: 'sad', soothe: 'comfort', turn: 'turn'};
const tigerAliases = {...normalAliases, move: 'run', affection: 'pet',
  yawn: 'yawn', jump: 'jump', roll: 'roll', celebrate: 'celebrate'};
for (const species of ['tiger', ...catalog.species]) {
  const model = species === 'tiger' ? w.TigerActionPlan : w.CompanionActionPlan;
  for (const stage of ['egg', 'juvenile', 'growing', 'adult']) {
    for (const skin of stage === 'egg' ? ['base'] : ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const definitions = species === 'tiger'
        ? Object.keys(model.definitions).filter(id => model.appropriate(id, stage)).map(id => ({id}))
        : model.definitions(species, stage);
      const ids = new Set(definitions.map(d => d.id));
      const aliases = stage === 'egg' ? {idle: 'idle', eggWiggle: 'wobble'}
        : {...(species === 'tiger' ? tigerAliases : normalAliases)};
      // These aliases reflect the actual pictured gesture, not the historical
      // name of an atlas. Grooming/stretching must not be sold as a full roll.
      if (stage !== 'egg' && species !== 'tiger') {
        // The tap action is a response to the child's touch, so use each
        // identity's own friendly social response rather than a human hand.
        aliases.affection = 'hello';
        // The workbench defines a distinct, species-authored rest/ground
        // gesture for every companion. The user-facing label comes from that
        // species profile (e.g. a snake coils and a fox investigates); do not
        // imply that every animal performs the same full-body tumble.
        aliases.roll = 'roll';
        if (species === 'dragon') aliases.yawn = 'signature';
        if (['snake', 'rooster', 'phoenix'].includes(species)) {
          // These source atlases contain tongue-flick/preening/feather-stretch
          // sequences, not a verified yawn. The app labels them accordingly.
          aliases.yawn = 'signature';
        }
        if (['cat', 'dog', 'fox'].includes(species)) aliases.jump = 'extra';
      }
      if (stage === 'egg' && (species === 'tiger' ||
        model.build({species, stage, skin, id: 'hatch'}).endState === 'hatched')) {
        aliases.hatch = 'hatch';
      }
      const sheet = `${identity}/${stage === 'egg' ? 'shell' : 'greeting'}`;
      const preview = {sheet, frame: 0};
      const bindings = {};
      // Keep all workbench gestures, including species-specific extras, even
      // when they do not yet satisfy a production action requirement.
      for (const id of new Set([...ids, 'idle'])) {
        for (const fromState of stage === 'egg' ? ['idle'] : ['idle', 'resting', 'sleeping', 'sad']) {
          let plan;
          if (id === 'idle' && !ids.has(id)) {
            let pose = {...preview, ms: 200};
            if (stage !== 'egg' && fromState !== 'idle') {
              const restingAction = {sleeping: 'sleep', resting: 'lie', sad: 'sad'}[fromState];
              const resting = model.build({species, stage, skin, id: restingAction, fromState});
              pose = {...resting.endpoint, ms: 200};
              if (species === 'tiger') pose.sheet = `tiger/${pose.sheet}`;
            }
            plan = {enter: [pose], cycle: [], exit: [], endpoint: pose,
              cycles: 1, repeatable: false, endState: fromState};
          } else {
            plan = model.build({species, stage, skin, id, fromState});
            if (species === 'tiger') {
              const qualify = pose => ({...pose, sheet: `tiger/${pose.sheet}`});
              for (const section of ['enter', 'cycle', 'exit']) plan[section] = plan[section].map(qualify);
              plan.endpoint = qualify(plan.endpoint);
            }
          }
          const key = `${identity}/${id}/${fromState}`;
          plans[key] = {identity, action: id, fromState,
            enter: plan.enter, cycle: plan.cycle, exit: plan.exit,
            endpoint: plan.endpoint, cycles: plan.cycles,
            repeatable: plan.repeatable, endState: plan.endState};
        }
      }
      for (const [action, legacy] of Object.entries(aliases)) {
        if (legacy !== 'idle' && !ids.has(legacy)) continue;
        bindings[action] = Object.fromEntries((stage === 'egg' ? ['idle']
          : ['idle', 'resting', 'sleeping', 'sad']).map(state => [state, `${identity}/${legacy}/${state}`]));
      }
      identities[identity] = {preview, bindings};
    }
  }
}
// Candidate yawn sheets are an exact-identity action, not a generic alias.
// They transition from the current state into the species' seated posture,
// play the full yawn atlas, then return to the matching neutral rest pose.
for (const species of ['mouse', 'fox']) {
  for (const stage of ['juvenile', 'growing', 'adult']) {
    for (const skin of ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const restKey = `${identity}/rest`;
      const restSheet = catalog.sheets[restKey];
      const candidateKey = `${identity}/yawn`;
      if (!actionCandidates.sheets[candidateKey] || !restSheet) {
        throw new Error(`Incomplete candidate yawn identity: ${identity}`);
      }
      const sitFrame = restSheet.poses.findIndex(pose =>
        /\b(sit|sitting|seated)\b/i.test(pose));
      if (sitFrame < 1) throw new Error(`No seated transition in ${restKey}`);
      const toSit = Array.from({length: sitFrame + 1}, (_, frame) => ({
        sheet: restKey, frame, ms: frame === 0 ? 180 : 120,
      }));
      const fromSit = species === 'mouse' ? [13, 14, 15] : [14, 15];
      const leaveSit = fromSit.map((frame, index) => ({
        sheet: restKey, frame, ms: index === fromSit.length - 1 ? 240 : 150,
      }));
      for (const fromState of ['idle', 'resting', 'sleeping', 'sad']) {
        let recovery = [];
        if (fromState === 'resting' || fromState === 'sleeping') {
          const standing = modelFor(species).build({species, stage, skin,
            id: 'stand', fromState});
          recovery = standing.enter;
        } else if (fromState === 'sad') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'comfort', fromState}).enter;
        }
        const enter = [...recovery, ...toSit,
          ...Array.from({length: 16}, (_, frame) => ({
            sheet: candidateKey, frame,
            ms: [180, 130, 100, 90, 90, 110, 180, 100,
              100, 120, 140, 180, 180, 150, 190, 240][frame],
          })), ...leaveSit];
        const endpoint = leaveSit.at(-1);
        plans[`${identity}/yawn/${fromState}`] = {
          identity, action: 'yawn', fromState, enter, cycle: [], exit: [],
          endpoint, cycles: 1, repeatable: false, endState: 'idle',
        };
      }
      identities[identity].bindings.yawn = Object.fromEntries(
        ['idle', 'resting', 'sleeping', 'sad'].map(state =>
          [state, `${identity}/yawn/${state}`]));
    }
  }
}
// These are short takeoff/leap clips cut from each exact identity's own
// locomotion sheet. Rabbit gets one hop, the rooster its short hop/flight, and
// dragon/phoenix one takeoff-and-landing arc; none borrows another species'
// visible frames. Their ordinary locomotion remains a separate longer cycle.
for (const [species, frames] of Object.entries(jumpClips)) {
  for (const stage of ['growing', 'adult']) {
    for (const skin of ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const sheet = `${identity}/locomotion`;
      if (!sheets[sheet] || frames.some(frame => frame >= sheets[sheet].frameCount)) {
        throw new Error(`Incomplete exact-identity jump clip: ${identity}`);
      }
      for (const fromState of ['idle', 'resting', 'sleeping', 'sad']) {
        let recovery = [];
        if (fromState === 'resting' || fromState === 'sleeping') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'stand', fromState}).enter;
        } else if (fromState === 'sad') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'comfort', fromState}).enter;
        }
        const enter = [...recovery, ...frames.map((frame, index) => ({
          sheet, frame,
          ms: index === 0 ? 180 : index >= frames.length - 2 ? 190 : 115,
        }))];
        const endpoint = enter.at(-1);
        plans[`${identity}/jump/${fromState}`] = {
          identity, action: 'jump', fromState, enter, cycle: [], exit: [],
          endpoint, cycles: 1, repeatable: false, endState: 'idle',
        };
      }
      identities[identity].bindings.jump = Object.fromEntries(
        ['idle', 'resting', 'sleeping', 'sad'].map(state =>
          [state, `${identity}/jump/${state}`]));
    }
  }
}
// New yawn atlases use the exact identity's upright neutral reference frame.
// Recover from the current pose, play one fully authored 16-frame yawn, then
// stop on its own neutral endpoint. They remain candidate-only pending review.
const candidateYawnV3 = existsSync(path.join(root,
  'action-mapping-v3-yawn-candidates/candidate-sheets.json'))
  ? read(path.join(root, 'action-mapping-v3-yawn-candidates/candidate-sheets.json'))
  : {sheets: {}};
for (const species of ['cat', 'dog', 'horse', 'lion', 'monkey', 'ox', 'pig', 'rabbit', 'sheep']) {
  for (const stage of ['juvenile', 'growing', 'adult']) {
    for (const skin of ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const candidateKey = `${identity}/yawn`;
      if (!candidateYawnV3.sheets[candidateKey]) continue;
      const enterFrames = Array.from({length: 16}, (_, frame) => ({
        sheet: candidateKey, frame,
        ms: [180, 180, 140, 130, 110, 100, 100, 120,
          360, 100, 100, 140, 170, 180, 180, 260][frame],
      }));
      for (const fromState of ['idle', 'resting', 'sleeping', 'sad']) {
        let recovery = [];
        if (fromState === 'resting' || fromState === 'sleeping') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'stand', fromState}).enter;
        } else if (fromState === 'sad') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'comfort', fromState}).enter;
        }
        const enter = [...recovery, ...enterFrames];
        const endpoint = enter.at(-1);
        plans[`${identity}/yawn/${fromState}`] = {
          identity, action: 'yawn', fromState, enter, cycle: [], exit: [],
          endpoint, cycles: 1, repeatable: false, endState: 'idle',
        };
      }
      identities[identity].bindings.yawn = Object.fromEntries(
        ['idle', 'resting', 'sleeping', 'sad'].map(state =>
          [state, `${identity}/yawn/${state}`]));
    }
  }
}
// Full jump candidates have their own preparation, flight (or calf buck),
// landing and recovery. Each atlas is tied to the exact species/stage/skin.
// Timing differs by species; a calf's supported kick is not a mouse's hop.
const candidateJumpV3 = existsSync(path.join(root,
  'action-mapping-v3-jump-candidates/candidate-sheets.json'))
  ? read(path.join(root, 'action-mapping-v3-jump-candidates/candidate-sheets.json'))
  : {sheets: {}};
const jumpTimings = {
  mouse: [150, 140, 130, 110, 90, 80, 85, 90, 95, 100, 110, 140, 150, 160, 180, 240],
  ox: [180, 180, 180, 160, 140, 130, 120, 140, 160, 140, 160, 200, 180, 190, 210, 260],
  horse: [180, 160, 150, 140, 110, 100, 105, 120, 125, 130, 140, 180, 170, 180, 200, 240],
  lion: [200, 180, 180, 160, 110, 100, 105, 115, 120, 130, 140, 180, 180, 190, 210, 260],
  monkey: [160, 160, 150, 140, 105, 95, 100, 115, 120, 130, 140, 170, 160, 170, 180, 240],
  pig: [180, 170, 160, 150, 115, 105, 110, 120, 125, 140, 150, 190, 180, 180, 200, 260],
  sheep: [160, 150, 140, 130, 100, 95, 100, 110, 115, 130, 140, 170, 160, 170, 180, 240],
};
for (const [species, timings] of Object.entries(jumpTimings)) {
  for (const stage of ['growing', 'adult']) {
    for (const skin of ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const candidateKey = `${identity}/jump`;
      if (!candidateJumpV3.sheets[candidateKey]) continue;
      const frames = timings.map((ms, frame) => ({sheet: candidateKey, frame, ms}));
      for (const fromState of ['idle', 'resting', 'sleeping', 'sad']) {
        let recovery = [];
        if (fromState === 'resting' || fromState === 'sleeping') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'stand', fromState}).enter;
        } else if (fromState === 'sad') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'comfort', fromState}).enter;
        }
        const enter = [...recovery, ...frames];
        plans[`${identity}/jump/${fromState}`] = {
          identity, action: 'jump', fromState, enter, cycle: [], exit: [],
          endpoint: enter.at(-1), cycles: 1, repeatable: false, endState: 'idle',
        };
      }
      identities[identity].bindings.jump = Object.fromEntries(
        ['idle', 'resting', 'sleeping', 'sad'].map(state =>
          [state, `${identity}/jump/${state}`]));
    }
  }
}
// A few companions cannot make a distinct seated/resting posture in their
// current reviewed art. Those actions stay absent in the app catalog instead
// of borrowing another species' pose or relabeling a lie-down animation.
for (const species of Object.keys(sitFrames)) {
  if (sitUnavailable.has(species)) continue;
  for (const stage of ['juvenile', 'growing', 'adult']) {
    for (const skin of ['adventure', 'playful', 'mythic']) {
      const identity = `${species}/${stage}/${skin}`;
      const restKey = `${identity}/rest`;
      const restSheet = sheets[restKey];
      if (!restSheet) throw new Error(`Missing exact-identity rest sheet: ${restKey}`);
      const targetFrame = species === 'tiger' ? 2
        : catalog.sheets[restKey].poses.findIndex(pose => sitFrames[species].test(pose));
      if (targetFrame < 1 || targetFrame >= restSheet.frameCount) {
        throw new Error(`No species-specific settle pose in ${restKey}`);
      }
      for (const fromState of ['idle', 'resting', 'sleeping', 'sad']) {
        let recovery = [];
        if (fromState === 'resting' || fromState === 'sleeping') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'stand', fromState}).enter;
        } else if (fromState === 'sad') {
          recovery = modelFor(species).build({species, stage, skin,
            id: 'comfort', fromState}).enter;
        }
        if (species === 'tiger') {
          recovery = recovery.map(pose => ({...pose, sheet: `tiger/${pose.sheet}`}));
        }
        const settle = Array.from({length: targetFrame + 1}, (_, frame) => ({
          sheet: restKey, frame, ms: frame === targetFrame ? 620 : 145,
        }));
        const enter = [...recovery, ...settle];
        const endpoint = enter.at(-1);
        plans[`${identity}/sit/${fromState}`] = {
          identity, action: 'sit', fromState, enter, cycle: [], exit: [],
          endpoint, cycles: 1, repeatable: false, endState: 'resting',
        };
      }
      identities[identity].bindings.sit = Object.fromEntries(
        ['idle', 'resting', 'sleeping', 'sad'].map(state =>
          [state, `${identity}/sit/${state}`]));
    }
  }
}
// The companion workbench has no anthropomorphic celebration loop. Reuse its
// exact-identity, species-authored positive recovery gesture as the adult
// milestone response (tail, ears, crest, coil, or posture varies by species).
for (const species of catalog.species) {
  for (const skin of ['adventure', 'playful', 'mythic']) {
    const identity = `${species}/adult/${skin}`;
    identities[identity].bindings.celebrate = Object.fromEntries(
      ['idle', 'resting', 'sleeping', 'sad'].map(state => {
        const sourceKey = `${identity}/comfort/${state}`;
        const targetKey = `${identity}/celebrate/${state}`;
        const sourcePlan = plans[sourceKey];
        plans[targetKey] = {...sourcePlan, action: 'celebrate'};
        return [state, targetKey];
      }));
  }
}
// Only these seven tiger identities had anthropomorphic bipedal locomotion.
// The juvenile/adult mythic tiger already walks on four limbs; keep those
// plans and all other animals untouched. Source snapshots remain immutable.
const quadrupedTigerIdentities = [
  'tiger/juvenile/adventure', 'tiger/juvenile/playful',
  'tiger/growing/adventure', 'tiger/growing/playful', 'tiger/growing/mythic',
  'tiger/adult/adventure', 'tiger/adult/playful',
];
const quadrupedManifest = path.join(root, 'tiger-quadruped-v1/candidate-sheets.json');
if (existsSync(quadrupedManifest)) {
  const candidates = read(quadrupedManifest);
  const expectedKeys = quadrupedTigerIdentities.map(id => `${id}/quadruped`);
  if (Object.keys(candidates.sheets).length !== expectedKeys.length ||
      expectedKeys.some(key => !candidates.sheets[key])) {
    throw new Error('Tiger quadruped update must include exactly seven identities');
  }
  for (const identity of quadrupedTigerIdentities) {
    const sheet = `${identity}/quadruped`;
    if (sheets[sheet].frameCount !== 16) {
      throw new Error(`Incomplete quadruped transition/cycle: ${identity}`);
    }
    const poses = (indices, ms) => indices.map((frame, i) => ({
      sheet, frame, ms: Array.isArray(ms) ? ms[i] : ms,
    }));
    const originalEntry = plans[identities[identity].bindings.move.idle].enter;
    for (const state of ['idle', 'resting', 'sleeping', 'sad']) {
      const key = identities[identity].bindings.move[state];
      const previous = plans[key];
      // Preserve the exact existing wake, rise or comfort sequence, removing
      // only the old bipedal run-in. Those sections precede the locomotion atlas.
      const entryStart = previous.enter.length - originalEntry.length;
      if (!originalEntry.length || entryStart < 0 ||
          originalEntry.some((pose, index) => {
            const actual = previous.enter[entryStart + index];
            return actual.sheet !== pose.sheet || actual.frame !== pose.frame ||
              actual.ms !== pose.ms;
          })) {
        throw new Error(`Unexpected movement recovery: ${identity}/${state}`);
      }
      const recovery = previous.enter.slice(0, entryStart);
      const endpoint = {...identities[identity].preview, ms: 200};
      plans[key] = {...previous,
        enter: [...recovery, ...poses([0, 1, 2, 3], [80, 130, 140, 120])],
        cycle: poses([4, 5, 6, 7, 8, 9, 10, 11], 120),
        exit: [...poses([12, 13, 14, 15], [140, 150, 150, 100]), endpoint],
        endpoint, cycles: 3, repeatable: true, endState: 'idle',
      };
    }
  }
}
// Front/rear walking and grounded turns are optional playback variants, not
// additional menu actions. Keep the existing side movement plans unchanged.
const directionalManifest = path.join(root, 'tiger-directional-v1/candidate-sheets.json');
if (existsSync(directionalManifest)) {
  const candidates = read(directionalManifest);
  const tigerIds = Object.keys(identities).filter(id => id.startsWith('tiger/') && !id.includes('/egg/'));
  const expected = tigerIds.flatMap(id => [`${id}/moveFront`, `${id}/moveBack`]);
  if (Object.keys(candidates.sheets).length !== expected.length ||
      expected.some(key => !candidates.sheets[key] || sheets[key].frameCount !== 16)) {
    throw new Error('Upright tiger movement requires both directions for all nine identities');
  }
  for (const identity of tigerIds) {
    for (const action of ['moveFront', 'moveBack']) {
      const sheet = `${identity}/${action}`;
      const poses = indices => indices.map(frame => ({sheet, frame, ms: 110}));
      identities[identity].bindings[action] = {};
      for (const state of ['idle', 'resting', 'sleeping', 'sad']) {
        const key = `${identity}/${action}/${state}`;
        const exit = poses([12, 13, 14, 15]);
        plans[key] = {identity, action, fromState: state, endState: 'idle',
          enter: poses([0, 1, 2, 3]), cycle: poses([4, 5, 6, 7, 8, 9, 10, 11]),
          exit, endpoint: exit.at(-1), cycles: 1, repeatable: true};
        identities[identity].bindings[action][state] = key;
      }
    }
  }
}
const document = {schemaVersion: 1, artReviewStatus: 'pending-user-review',
  sourcePolicy: 'Immutable original art plus exact-identity whole-pose candidates; seven tiger side moves corrected to quadrupedal and nine identities receive upright front/rear turn and walk variants.',
  sheets, identities, plans};
writeFileSync(output, JSON.stringify(document) + '\n', {flag: 'wx'});
console.log(`Exported ${Object.keys(identities).length} identities, ${Object.keys(plans).length} state-specific plans. Art review remains separate.`);
