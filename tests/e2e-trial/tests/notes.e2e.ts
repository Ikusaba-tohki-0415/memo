import { appendFile, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import path from 'node:path';
import { test } from '@e2e-dev/desktop';
import { expect } from 'e2e';

// Each test does what one step of tests/e2e/e2e-panel-helper.swift does. verdict.mjs looks for the messages below in a
// failure, to tell a caught defect from a run that broke somewhere else.

// The engine passes the app no variable of ours, so MEMO_NOTES_PATH cannot point it at a file of the run's own and MEMO
// uses its default one. A MEMO with no notes file opens its panel by itself, so no test needs a hotkey.
const folder = path.join(homedir(), 'Library/Application Support/MEMO');
const notesFile = path.join(folder, 'notes.md');
const notes = () => readFile(notesFile, 'utf8').catch(() => '');

interface App {
  open(): Promise<void>;
  screenshot(label?: string): Promise<string>;
}

async function openFirstRun(app: App) {
  // This deletes the notes MEMO keeps for whoever is logged in.
  if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted') {
    throw new Error('refused: this deletes the notes in the home folder, so it runs only on a GitHub-hosted runner');
  }
  await rm(folder, { recursive: true, force: true });
  await app.open();
  await expect.poll(notes, { message: 'MEMO writes its first notes file' }).toContain('double-tap Shift');
}

/** Replaces the notes file the way editors do. */
async function replaceNotes(text: string) {
  await writeFile(`${notesFile}.staging`, text);
  await rename(`${notesFile}.staging`, notesFile);
}

/** A picture is evidence, not a check: without Screen Recording the test still goes on. */
async function picture(app: App, label: string) {
  await app.screenshot(label).catch((error: unknown) => console.log(`no picture ${label}: ${String(error)}`));
}

test('delete-done: the trash button deletes every done note, after asking', async ({ app, screen }) => {
  const seed = '## Alpha\n- [ ] alpha one\n- [x] alpha done\n- [ ] alpha three\n\n## Beta\n- [x] beta done\n- [ ] beta one\n';
  const open = '## Alpha\n- [ ] alpha one\n- [ ] alpha three\n\n## Beta\n- [ ] beta one\n';
  await openFirstRun(app);
  await replaceNotes(seed);
  await expect(screen.getByText('beta done').first()).toBeVisible();

  const trash = screen.getByRole('button', 'Delete Done Notes');
  const cancel = screen.getByRole('button', 'Cancel');
  await trash.tap();
  await expect(cancel, 'the button asks first').toBeVisible();
  await picture(app, 'delete-done-dialog');
  expect(await notes(), 'asking deletes nothing').toBe(seed);
  await cancel.tap();
  await expect(cancel).toBeHidden();
  expect(await notes(), 'Cancel keeps every note').toBe(seed);

  await trash.tap();
  await screen.getByRole('button', 'Delete').tap();
  // The whole file in one check, so deleting nothing, too little or too much all fail here.
  await expect.poll(notes, { message: 'Delete removes the done notes of every section', timeout: 10_000 }).toBe(open);
  await picture(app, 'delete-done-after');
  await expect(trash, 'the button is disabled with no done notes').toBeDisabled();
});

test('circle: clicking the circle marks the note done and not done', async ({ app, screen }) => {
  await openFirstRun(app);
  await screen.getByRole('button', 'Mark done').tap();
  await expect.poll(notes, { message: 'clicking the circle marks the note done' }).toContain('- [x] Select text');
  await expect(screen.getByRole('button', 'Mark not done')).toBeVisible();
  await picture(app, 'circle-done');
  await screen.getByRole('button', 'Mark not done').tap();
  await expect.poll(notes, { message: 'clicking the circle again marks it not done' }).toContain('- [ ] Select text');
});

test('reload: the panel follows edits other apps make to the notes file', async ({ app, screen }) => {
  await openFirstRun(app);
  await appendFile(notesFile, '- [ ] appended in place\n');
  await expect(screen.getByText('appended in place').first(), 'an in-place append shows up').toBeVisible();
  await replaceNotes(`${await notes()}- [ ] replaced atomically\n`);
  await expect(screen.getByText('replaced atomically').first(), 'an atomic replace shows up').toBeVisible();
  await appendFile(notesFile, '- [ ] appended again\n');
  await picture(app, 'reload-before-last-check');
  await expect(
    screen.getByText('appended again').first(),
    'the notes file is still watched after an atomic replace',
  ).toBeVisible();
});
