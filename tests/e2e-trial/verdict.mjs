// Writes the second trial's tables. Usage: verdict.mjs E2E_OUT LOGS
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

const check = 'Delete removes the done notes of every section';
const tests = ['delete-done', 'circle', 'reload'];
const defects = ['delete-done-none', 'delete-done-partial'];
const healthyRuns = 10;
const defectRuns = 3;

function original(variant) {
  const log = read(path.join(logs, `${variant}-original-trash.txt`));
  if (log === undefined) return 'NOT RUN';
  const line = log.split('\n').find((text) => text.startsWith(`PASS: ${check} (`) || text.startsWith(`FAIL: ${check} (`));
  return line === undefined ? 'OTHER' : line.slice(0, 4);
}

function results(variant, id) {
  const text = read(path.join(e2eOut, variant, 'report.json'));
  if (text === undefined) return [];
  return JSON.parse(text).run.results.filter((result) => result.titlePath.at(-1).startsWith(`${id}:`));
}

/** PASS or FAIL only when all `runs` repeats ran and agree; a FAIL must be at `check`. Anything else is OTHER. */
function e2e(variant, id, runs) {
  const own = results(variant, id);
  if (own.length === 0) return 'NOT RUN';
  if (own.length !== runs) return 'OTHER';
  if (own.every((result) => result.status === 'passed')) return 'PASS';
  const caught = own.every((result) => result.status === 'failed' && result.attempts.at(-1)?.error?.message.includes(check));
  return caught ? 'FAIL' : 'OTHER';
}

let good = true;
const rows = defects.map((defect) => {
  const cells = [
    original('healthy'),
    e2e('healthy', 'delete-done', healthyRuns),
    original(defect),
    e2e(defect, 'delete-done', defectRuns),
    ...tests.slice(1).map((id) => e2e(defect, id, defectRuns)),
  ];
  const yes = cells.join() === 'PASS,PASS,FAIL,FAIL,PASS,PASS';
  good &&= yes;
  return `| ${defect} | ${cells.join(' | ')} | ${yes ? 'yes' : 'no'} |`;
});

const stability = tests.map((id) => {
  const own = results('healthy', id);
  const passed = own.filter((result) => result.status === 'passed').length;
  const seconds = own.map((result) => result.attempts.at(-1).durationMs / 1000).sort((a, b) => a - b);
  const show = (value) => (value === undefined ? '-' : value.toFixed(1));
  good &&= passed === healthyRuns && own.length === healthyRuns;
  return `| ${id} | ${passed} of ${healthyRuns} | ${show(seconds[0])} | ${show(seconds[Math.floor(seconds.length / 2)])} | ${show(seconds.at(-1))} |`;
});

const errors = ['healthy', ...defects].flatMap((variant) =>
  tests.flatMap((id) =>
    results(variant, id).flatMap((result) =>
      result.attempts
        .filter((attempt) => attempt.error)
        .map(({ error }) => `- ${variant}, ${id}, run ${result.repeat + 1}: ${error.message.split('\n').slice(0, 3).join(' / ')}`),
    ),
  ),
);

const seconds = ['healthy', ...defects].flatMap((variant) =>
  ['install', 'e2e', 'original-trash'].flatMap((kind) => {
    const line = read(path.join(logs, `${variant}-${kind}.exit`));
    return line === undefined ? [] : [`| ${variant} | ${kind} | ${line.trim().split(' ').join(' | ')} |`];
  }),
);

const page = [
  '### Does the rewritten delete-done test catch what the original catches?',
  `| Defect | Original, healthy | e2e, healthy (${healthyRuns} runs) | Original, defect | e2e, defect (${defectRuns} runs) | circle, defect | reload, defect | Caught alike |`,
  '| --- | --- | --- | --- | --- | --- | --- | --- |',
  ...rows,
  '',
  'Wanted: PASS, PASS, FAIL, FAIL, PASS, PASS. OTHER is a run that broke somewhere else than at the check, or repeats that disagree.',
  '',
  '### Are the e2e tests stable on the healthy app?',
  '| Test | Passed | Fastest, s | Median, s | Slowest, s |',
  '| --- | --- | --- | --- | --- |',
  ...stability,
  '',
  '| Build | Step | Exit | Seconds |',
  '| --- | --- | --- | --- |',
  ...seconds,
  '',
  ...errors,
  '',
].join('\n');
console.log(page);
writeFileSync(path.join(logs, 'verdict.txt'), page);
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, page);
process.exit(good ? 0 : 1);
