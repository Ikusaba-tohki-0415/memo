// Compares the original on-screen test with the e2e version, one row per defect. Usage: verdict.mjs E2E_OUT LOGS
// A run that broke somewhere else than at the expected check is OTHER, never a caught defect.
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';

const [e2eOut, logs] = process.argv.slice(2);
const read = (file) => {
  try {
    return readFileSync(file, 'utf8');
  } catch {
    return undefined;
  }
};

// `check` is the line of tests/e2e/e2e-panel-helper.swift that catches the defect, `message` the assertion of the e2e test.
const candidates = [
  { id: 'delete-done', scenario: 'trash', check: 'Delete removes the done notes of every section', message: 'Delete removes the done notes of every section' },
  { id: 'circle', scenario: 'main', check: 'clicking the circle marks the note done', message: 'clicking the circle marks the note done' },
  { id: 'reload', scenario: 'main', check: 'the notes file is still watched after an atomic replace', message: 'the notes file is still watched after an atomic replace' },
];

function original(variant, { scenario, check }) {
  const log = read(path.join(logs, `${variant}-original-${scenario}.txt`));
  if (log === undefined) return 'NOT RUN';
  const line = log.split('\n').find((text) => text.startsWith(`PASS: ${check} (`) || text.startsWith(`FAIL: ${check} (`));
  return line === undefined ? 'OTHER' : line.slice(0, 4);
}

function results(variant) {
  const text = read(path.join(e2eOut, variant, 'report.json'));
  return text === undefined ? undefined : JSON.parse(text).run.results;
}

/** PASS when every repeat passed, FAIL when every one failed at `message`, OTHER for anything else, with the errors seen. */
function e2e(variant, { id, message }) {
  const own = results(variant)?.filter((result) => result.titlePath.at(-1).startsWith(`${id}:`)) ?? [];
  if (own.length === 0) return { verdict: 'NOT RUN', errors: [] };
  const errors = own.flatMap((result) => result.attempts.map((attempt) => attempt.error).filter(Boolean));
  if (own.every((result) => result.status === 'passed')) return { verdict: 'PASS', errors };
  const expected = own.every((result) => result.status === 'failed' && result.attempts.at(-1)?.error?.message.includes(message));
  return { verdict: expected ? 'FAIL' : 'OTHER', errors };
}

const rows = [];
const notes = [];
let replaceable = 0;
for (const candidate of candidates) {
  const healthy = { original: original('healthy', candidate), e2e: e2e('healthy', candidate) };
  const broken = { original: original(candidate.id, candidate), e2e: e2e(candidate.id, candidate) };
  // The other two tests must still pass on this build, or the failure says little about this defect.
  const others = candidates.filter((other) => other !== candidate).map((other) => e2e(candidate.id, other).verdict);
  const originalWorks = healthy.original === 'PASS' && broken.original === 'FAIL';
  const e2eWorks = healthy.e2e.verdict === 'PASS' && broken.e2e.verdict === 'FAIL' && others.every((verdict) => verdict === 'PASS');
  const missed = healthy.e2e.verdict === 'PASS' && broken.e2e.verdict === 'PASS';
  const answer = e2eWorks && originalWorks ? 'yes' : missed ? 'no: missed the defect' : e2eWorks ? 'unclear: the original did not tell them apart' : 'unclear: see the logs';
  if (answer === 'yes') replaceable += 1;
  rows.push(`| ${candidate.id} | ${healthy.original} | ${healthy.e2e.verdict} | ${broken.original} | ${broken.e2e.verdict} | ${others.join(', ')} | ${answer} |`);
  for (const [build, { verdict, errors }] of [['healthy', healthy.e2e], ['defect', broken.e2e]]) {
    for (const error of errors) notes.push(`- ${candidate.id}, ${build}, ${verdict}: ${error.category} ${error.code}: ${error.message.split('\n')[0]}`);
  }
}
const seconds = [];
for (const variant of ['healthy', ...candidates.map(({ id }) => id)]) {
  for (const kind of ['e2e', 'original-trash', 'original-main']) {
    const line = read(path.join(logs, `${variant}-${kind}.exit`));
    if (line !== undefined) seconds.push(`| ${variant} | ${kind} | ${line.trim().split(' ').join(' | ')} |`);
  }
}
const page = [
  '### Could e2e replace these on-screen checks?',
  '| Check | Original, healthy | e2e, healthy (3 runs) | Original, defect | e2e, defect | Other e2e tests, defect | Replaceable |',
  '| --- | --- | --- | --- | --- | --- | --- |',
  ...rows,
  '',
  'Wanted: PASS, PASS, FAIL, FAIL, PASS, PASS. OTHER is a run that broke before or somewhere else than at the check.',
  '',
  '| Build | Test | Exit | Seconds |',
  '| --- | --- | --- | --- |',
  ...seconds,
  '',
  ...notes,
  '',
].join('\n');
console.log(page);
writeFileSync(path.join(logs, 'verdict.txt'), page);
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, page);
process.exit(replaceable === candidates.length ? 0 : 1);
