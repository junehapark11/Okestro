export const TEST_EXECUTION_ENV: 'TEST_EXECUTION';

export const TEST_EXECUTION_LABEL: string;

export const CHANGE_TEST_EXECUTION_MENU: unique symbol;

export const EXECUTION_NETWORK_CHOICES: readonly string[];

export const EXECUTION_NETWORK_MANUAL_LABEL: string;

export function sanitizeExecutionNetworkForFile(
  label: string,
): string;

export function executionNetworkFromEnv(
  env?: NodeJS.ProcessEnv,
): string;

export function resolveTestExecution(
  values?: Record<string, unknown>,
): string;

export function formatTestExecutionDisplay(
  values?: Record<string, unknown>,
): string;

export function printTestExecutionNumberedOptions(): void;

export function readTestExecutionSelection(
  input: import('node:readline').Interface,
  options?: {
    current?: string;
    printOptions?: boolean;
  },
): Promise<string | symbol>;

export function promptTestExecutionChoice(
  input: import('node:readline').Interface,
  options?: { heading?: string },
): Promise<string | symbol>;

export function changeTestExecution(
  input: import('node:readline').Interface,
  environment: {
    updateEnv: (
      updates: Record<string, string>,
      sectionNames: string[],
    ) => unknown;
  },
  options?: { currentValue?: string },
): Promise<string | symbol>;

export function warnMissingTestExecution(): void;
