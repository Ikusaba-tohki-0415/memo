import { desktop } from '@e2e-dev/desktop';
import type { E2EConfig } from 'e2e';

// Trial only. No agent and no model: every step is a locator or an assertion, so a run needs no account and no key.
export default {
  projectId: 'screen-trial',
  cache: 'off',
  targets: [{ name: 'mac', engine: desktop(), app: { appPath: '../../build/MEMO.app' } }],
  workers: 1,
  retries: 0,
  timeout: 60_000,
  launchTimeout: 30_000,
  actionTimeout: 10_000,
  assertionTimeout: 10_000,
  trace: 'on',
} satisfies E2EConfig;
