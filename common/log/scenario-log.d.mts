export function buildLogFileName(
  scenario: string,
  date?: Date,
  logDir?: string,
): string;

export function productFromLogDir(
  logDir?: string,
): string;

export function browserModeLabel(): string;

export function countLogTests(
  rootDir: string,
  target?: string,
  logDir?: string,
): number;

export function formatLogOs(): string;

export function buildLogHeader(
  scenario: string,
  date?: Date,
  meta?: {
    logDir?: string;
    rootDir?: string;
    target?: string;
    product?: string;
    browser?: string;
    tests?: number;
    executionNetwork?: string;
  },
): string;
