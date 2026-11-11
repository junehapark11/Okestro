import { basename, dirname } from 'node:path';
import type {
  FullConfig,
  Reporter,
  Suite,
  TestCase,
  TestResult,
  TestStep,
} from '@playwright/test/reporter';

import {
  isReportableTcStep,
  parseStepTitle,
  plannedStepsFromSpec,
} from '../reporting/scenario-steps';
import { mergeFailureReportLines } from '../utils/delete-failure-report';
import { isContrabassImageUploadSpecFile } from '../reporting/paths';
import { contrabassCreateSummaryTitle } from './contrabass-run-log';

/** common/utils/ui.mjs · log-shared.mts LINE_WIDTH 와 동일 값 유지. */
const LINE_WIDTH = 110;

/* 헤더 ═ 구분선과 같은 길이. TC 사이에는 ─ 를 쓴다. */
const TC_RULE = '─'.repeat(LINE_WIDTH);

type TcMark = 'PASS' | 'FAIL' | 'N/A' | 'SKIP';

type TcEntry = {
  key: string;
  index: number;
  total: number;
  displayId: string;
  tcName: string;
  unrunMark: 'N/A' | 'SKIP';
};

/**
 * TC 시작 시 [순서/총개수] tc_id tc_name 과 구분선을 남기고,
 * TC가 끝나면 PASS / FAIL / N/A 를 남긴다.
 * Contrabass·Viola 모두 runStep이 있으면 runStep 제목(TC)마다 헤더를 남기고,
 * runStep이 없으면 Contrabass는 테스트 제목(TC_TITLE) 한 건으로 남긴다.
 * 끝나지 않은 항목은 N/A 다. S09에서 호출되지 않은 단계는 SKIP 이다.
 * 실행이 끝나면 집계만 한 번 더 남긴다.
 */
export default class FailureSummaryReporter implements Reporter {
  private suite: Suite | undefined;

  private entries = new Map<string, TcEntry>();

  private opened = new Set<string>();

  private closed = new Set<string>();

  printsToStdio(): boolean {
    return true;
  }

  onBegin(_config: FullConfig, suite: Suite): void {
    this.suite = suite;
    this.entries = collectTcEntries(suite.allTests());
  }

  onTestBegin(test: TestCase): void {
    if (
      isViolaSpec(test.location.file)
      || contrabassUsesRunStepEntries(test.location.file)
    ) {
      return;
    }

    const entry = this.entries.get(test.id);

    if (!entry || this.opened.has(entry.key)) {
      return;
    }

    writeTcHeading(entry);
    this.opened.add(entry.key);
  }

  onStepBegin(test: TestCase, _result: TestResult, step: TestStep): void {
    if (
      (!isViolaSpec(test.location.file)
        && !contrabassUsesRunStepEntries(test.location.file))
      || !isTcStep(step)
    ) {
      return;
    }

    if (isViolaDeleteSpec(test.location.file)) {
      return;
    }

    const entry = this.entries.get(stepKey(test, step));

    if (!entry || this.opened.has(entry.key)) {
      return;
    }

    writeTcHeading(entry);
    this.opened.add(entry.key);
  }

  onStepEnd(test: TestCase, _result: TestResult, step: TestStep): void {
    if (
      (!isViolaSpec(test.location.file)
        && !contrabassUsesRunStepEntries(test.location.file))
      || !isTcStep(step)
    ) {
      return;
    }

    if (isViolaDeleteSpec(test.location.file)) {
      return;
    }

    const entry = this.entries.get(stepKey(test, step));

    if (!entry) {
      return;
    }

    const failed = Boolean(step.error);
    this.finishEntry(
      entry,
      failed ? 'FAIL' : 'PASS',
      step.duration,
      failed
        ? failureReason(entry.displayId, {
          errors: [step.error ?? {}],
        } as TestResult)
        : undefined,
    );
  }

  onTestEnd(test: TestCase, result: TestResult): void {
    if (isViolaDeleteSpec(test.location.file)) {
      return;
    }

    if (!isViolaSpec(test.location.file)) {
      if (contrabassUsesRunStepEntries(test.location.file)) {
        this.flushUnstarted(test, 'FAIL');
        this.flushUnstarted(test, 'N/A');
        return;
      }

      const entry = this.entries.get(test.id);

      if (!entry) {
        return;
      }

      if (
        isContrabassImageUploadSpecFile(test.location.file)
        && !imageUploadSpecHadRunStep(test, result)
      ) {
        this.finishEntry(
          entry,
          'N/A',
          result.duration,
        );
        return;
      }

      const outcome = testOutcome(result);
      this.finishEntry(
        entry,
        outcome,
        outcome === 'N/A' ? undefined : result.duration,
        outcome === 'FAIL'
          ? failureReason(entry.displayId || test.title, result)
          : undefined,
      );
      return;
    }

    this.flushUnstarted(test, 'FAIL');
    this.flushUnstarted(test, 'N/A');
  }

  onEnd(): void {
    const tests = this.suite?.allTests() ?? [];
    if (tests.length === 0) return;

    this.flushUnstarted(undefined, 'FAIL');
    this.flushUnstarted(undefined, 'N/A');

    const rows = buildTcRows(tests);
    const passed = rows.filter(row => row.outcome === 'pass');
    const failed = rows.filter(row => row.outcome === 'fail');
    const pending = rows.filter(row => row.outcome === 'pending');
    const skipped = rows.filter(row => row.outcome === 'skip');
    const finished = passed.length + failed.length;
    const wallClockMs = wallClockDuration(tests);

    const border = '═'.repeat(LINE_WIDTH);
    const lines = [
      titledBorder(runTitle(tests)),
      summaryLine('총 Test Case', String(rows.length)),
      '',
      summaryLine('PASS', String(passed.length)),
      summaryLine('FAIL', String(failed.length)),
      summaryLine('N/A', String(pending.length)),
      ...(skipped.length > 0
        ? [summaryLine('SKIP', String(skipped.length))]
        : []),
      '',
      summaryLine('TC 성공률', rate(passed.length, finished)),
      summaryLine('실행 완료율', rate(finished, rows.length)),
      summaryLine('총 수행 시간', formatDuration(wallClockMs)),
      '',
      ...formatDetail(rows, runTitle(tests), wallClockMs),
      border,
    ];
    process.stdout.write(`\n${lines.join('\n')}\n`);
  }

  private finishEntry(
    entry: TcEntry,
    outcome: TcMark,
    durationMs?: number,
    reason?: string,
  ) {
    if (this.closed.has(entry.key)) {
      return;
    }

    const started = this.opened.has(entry.key);

    if (!started) {
      writeTcHeading(entry);
      this.opened.add(entry.key);
    }

    writeTcResult(
      outcome,
      durationMs,
      outcome === 'FAIL' ? reason : undefined,
    );
    this.closed.add(entry.key);
  }

  /*
   * 시작만 하고 끝나지 않은 단계는 FAIL,
   * 계획에 있으나 호출되지 않은 단계는 N/A 로 닫습니다.
   * S09는 앞 단계 실패로 실행하지 않은 뒤 단계를 SKIP 으로 닫습니다.
   */
  private flushUnstarted(
    test: TestCase | undefined,
    mark: 'FAIL' | 'N/A',
  ) {
    for (const entry of this.entries.values()) {
      if (test && !entry.key.startsWith(`${test.id}\0`) && entry.key !== test.id) {
        continue;
      }

      const started = this.opened.has(entry.key);

      if (mark === 'FAIL' && !(started && !this.closed.has(entry.key))) {
        continue;
      }

      if (mark === 'N/A' && started) {
        continue;
      }

      this.finishEntry(
        entry,
        mark === 'N/A' ? entry.unrunMark : mark,
      );
    }
  }
}

/*
 * 터미널에서 한글 등은 글자 1개가 폭 2라서,
 * string.length 대신 표시 폭으로 맞춰 구분선 길이를 맞춥니다.
 */
function collectTcEntries(
  tests: TestCase[],
) {
  const fixed: Array<Omit<TcEntry, 'index' | 'total'>> = [];

  for (const test of tests) {
    if (isViolaDeleteSpec(test.location.file)) {
      continue;
    }

    if (isViolaSpec(test.location.file)) {
      for (const plan of plannedStepsFromSpec(test.location.file)) {
        fixed.push({
          key: `${test.id}\0${plan.tcId}`,
          displayId: plan.displayId,
          tcName: plan.tcName,
          unrunMark: isS09Spec(test.location.file) ? 'SKIP' : 'N/A',
        });
      }
      continue;
    }

    if (contrabassUsesRunStepEntries(test.location.file)) {
      for (const plan of plannedStepsFromSpec(test.location.file)) {
        fixed.push({
          key: `${test.id}\0${plan.tcId}`,
          displayId: plan.displayId,
          tcName: plan.tcName,
          unrunMark: 'N/A',
        });
      }
      continue;
    }

    const parsed = parseStepTitle(test.title);
    fixed.push({
      key: test.id,
      displayId: parsed.tcId.trim(),
      tcName: parsed.tcName.trim() || test.title,
      unrunMark: 'N/A',
    });
  }

  const total = fixed.length;
  const entries = new Map<string, TcEntry>();

  fixed.forEach((item, index) => {
    entries.set(item.key, {
      ...item,
      index: index + 1,
      total,
    });
  });

  return entries;
}

function stepKey(
  test: TestCase,
  step: TestStep,
) {
  const {
    tcId,
  } = parseStepTitle(step.title);

  return `${test.id}\0${normalizeTcId(tcId)}`;
}

function isTcStep(
  step: TestStep,
) {
  if (step.category !== 'test.step') {
    return false;
  }

  if (step.parent?.category === 'test.step') {
    return false;
  }

  const {
    tcId,
    tcName,
  } = parseStepTitle(step.title);

  return isReportableTcStep(tcId, tcName);
}

function testOutcome(
  result: TestResult,
): TcMark {
  if (result.status === 'skipped') {
    return 'SKIP';
  }

  if (result.status === 'passed') {
    return 'PASS';
  }

  return 'FAIL';
}

function formatTcHeading(
  entry: TcEntry,
) {
  const width = Math.max(2, String(Math.max(entry.total, 1)).length);
  const order = String(entry.index).padStart(width, '0');
  const count = String(entry.total).padStart(width, '0');
  const id = entry.displayId.trim();
  const name = entry.tcName.trim();
  const label = id && name
    ? `${id}  ${name}`
    : (id || name);

  return `[${order}/${count}] ${label}`;
}

function formatTcClock(
  ms: number,
) {
  const seconds = Math.max(0, ms / 1000);

  if (seconds < 60) {
    return `${seconds.toFixed(1)}s`;
  }

  const minutes = Math.floor(seconds / 60);
  const rest = Math.round(seconds % 60);

  return `${minutes}m ${String(rest).padStart(2, '0')}s`;
}

function formatResultLine(
  outcome: TcMark,
  durationMs?: number,
) {
  if (outcome === 'N/A') {
    return `  ${outcome}`;
  }

  const mark = outcome === 'PASS'
    ? '✅'
    : outcome === 'SKIP'
      ? '⚠️'
      : '❌';

  if (durationMs === undefined) {
    return `  ${mark} ${outcome}`;
  }

  return `  ${mark} ${outcome}  ${formatTcClock(durationMs)}`;
}

function writeTcHeading(
  entry: TcEntry,
) {
  process.stdout.write(
    `\n${TC_RULE}\n\n${formatTcHeading(entry)}\n\n`,
  );
}

function writeTcResult(
  outcome: TcMark,
  durationMs?: number,
  reason?: string,
) {
  const lines = [
    formatResultLine(outcome, durationMs),
  ];

  if (outcome === 'FAIL' && reason && reason !== '오류 내용 없음') {
    lines.push(`  ${reason}`);
  }

  process.stdout.write(`\n${lines.join('\n')}\n`);
}

function displayWidth(
  text: string,
) {
  let width = 0;

  for (const char of text) {
    width += /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/.test(char)
      ? 2
      : 1;
  }

  return width;
}

function titledBorder(
  title: string,
  width = LINE_WIDTH,
) {
  const inner = ` ${title} `;
  const innerWidth = displayWidth(inner);

  if (innerWidth >= width) {
    return '═'.repeat(width);
  }

  const side = width - innerWidth;
  const left = Math.floor(side / 2);
  const right = side - left;

  return `${'═'.repeat(left)}${inner}${'═'.repeat(right)}`;
}

type TestOutcome = 'pass' | 'fail' | 'pending' | 'skip';

type TcRow = {
  testTitle: string;
  testDurationMs: number;
  tcId: string;
  tcName: string;
  outcome: TestOutcome;
  durationMs: number;
  reason?: string;
};

function isViolaSpec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/product/viola/');
}

function isContrabassSpec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/product/contrabass/');
}

function contrabassUsesRunStepEntries(
  file: string,
) {
  if (!isContrabassSpec(file)) {
    return false;
  }

  if (isContrabassImageUploadSpecFile(file)) {
    return false;
  }

  return plannedStepsFromSpec(file).length > 0;
}

function plannedStepsForContrabassTest(
  test: TestCase,
) {
  const planned = plannedStepsFromSpec(test.location.file);

  if (!isContrabassImageUploadSpecFile(test.location.file)) {
    return planned;
  }

  const { tcId } = parseStepTitle(test.title);
  const normalized = normalizeTcId(tcId);

  return planned.filter(
    plan => normalizeTcId(plan.tcId) === normalized,
  );
}

function isViolaDeleteSpec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/product/viola/viola-common/delete/delete.spec.ts');
}

function isS09Spec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/viola/s9/');
}

function hasTcIdAndName(
  row: Pick<TcRow, 'tcId' | 'tcName'>,
) {
  return isReportableTcStep(row.tcId, row.tcName);
}

function buildTcRows(
  tests: TestCase[],
): TcRow[] {
  const rows: TcRow[] = [];

  for (const test of tests) {
    const result = test.results.at(-1);
    const testTitle = displayTestTitle(test);
    const testDurationMs = result?.duration ?? 0;
    const viola = isViolaSpec(test.location.file);

    /*
     * 전체 삭제는 삭제 1건 이상인 화면만 runStep으로 남기므로
     * 고정 화면 목록이 아니라 실행된 DEL 스텝만 TC로 집계합니다.
     */
    if (isViolaDeleteSpec(test.location.file)) {
      rows.push(
        ...buildDeleteTcRows(test, result).filter(hasTcIdAndName),
      );
      continue;
    }

    if (isContrabassImageUploadSpecFile(test.location.file)) {
      const planned = plannedStepsForContrabassTest(test);
      const executed = executedRunSteps(result);

      for (const plan of planned) {
        if (!hasTcIdAndName(plan)) {
          continue;
        }

        const step = executed.get(normalizeTcId(plan.tcId));

        if (!step) {
          rows.push({
            testTitle,
            testDurationMs,
            tcId: plan.tcId,
            tcName: plan.tcName,
            outcome: 'pending',
            durationMs: result?.duration ?? 0,
          });
          continue;
        }

        const softReasons = softFailureReasons(result);

        if (step.error || softReasons.has(plan.tcId)) {
          rows.push({
            testTitle,
            testDurationMs,
            tcId: plan.tcId,
            tcName: plan.tcName,
            outcome: 'fail',
            durationMs: step.duration,
            reason: softReasons.get(plan.tcId)
              ?? reasonFromError(plan.tcId, step.error?.message ?? ''),
          });
          continue;
        }

        rows.push({
          testTitle,
          testDurationMs,
          tcId: plan.tcId,
          tcName: plan.tcName,
          outcome: 'pass',
          durationMs: step.duration,
        });
      }

      continue;
    }

    const planned = plannedStepsForContrabassTest(test);

    if (planned.length === 0) {
      /*
       * Viola는 tc_id | tc_name 형식 runStep만 집계합니다.
       * 형식이 없으면 테스트 전체를 가짜 TC로 넣지 않습니다.
       */
      if (!viola) {
        rows.push(summarizeWholeTest(test, result));
      }
      continue;
    }

    const executed = executedRunSteps(result);
    const softReasons = softFailureReasons(result);

    for (const plan of planned) {
      if (!hasTcIdAndName(plan)) {
        continue;
      }

      const step = executed.get(plan.tcId);

      if (!step) {
        rows.push({
          testTitle,
          testDurationMs,
          tcId: plan.tcId,
          tcName: plan.tcName,
          outcome: isS09Spec(test.location.file) ? 'skip' : 'pending',
          durationMs: 0,
        });
        continue;
      }

      if (step.error || softReasons.has(plan.tcId)) {
        rows.push({
          testTitle,
          testDurationMs,
          tcId: plan.tcId,
          tcName: plan.tcName,
          outcome: 'fail',
          durationMs: step.duration,
          reason: softReasons.get(plan.tcId)
            ?? reasonFromError(plan.tcId, step.error?.message ?? ''),
        });
        continue;
      }

      rows.push({
        testTitle,
        testDurationMs,
        tcId: plan.tcId,
        tcName: plan.tcName,
        outcome: 'pass',
        durationMs: step.duration,
      });
    }
  }

  return rows;
}

function buildDeleteTcRows(
  test: TestCase,
  result: TestResult | undefined,
): TcRow[] {
  const testTitle = displayTestTitle(test);
  const testDurationMs = result?.duration ?? 0;
  const executed = executedRunSteps(result);
  const softReasons = softFailureReasons(result);
  const tcIds = [...new Set([
    ...executed.keys(),
    ...softReasons.keys(),
  ])].sort((left, right) => left.localeCompare(right, undefined, {
    numeric: true,
  }));

  return tcIds.map((tcId) => {
    const step = executed.get(tcId);
    const {
      tcName,
    } = parseStepTitle(step?.title ?? tcId);

    if (!step || step.error || softReasons.has(tcId)) {
      return {
        testTitle,
        testDurationMs,
        tcId,
        tcName,
        outcome: 'fail' as const,
        durationMs: step?.duration ?? 0,
        reason: softReasons.get(tcId)
          ?? reasonFromError(tcId, step?.error?.message ?? ''),
      };
    }

    return {
      testTitle,
      testDurationMs,
      tcId,
      tcName,
      outcome: 'pass' as const,
      durationMs: step.duration,
    };
  });
}

function summarizeWholeTest(
  test: TestCase,
  result: TestResult | undefined,
): TcRow {
  const id = wholeTestId(test);
  const testTitle = displayTestTitle(test);
  const testDurationMs = result?.duration ?? 0;

  if (!result || result.status === 'skipped') {
    return {
      testTitle,
      testDurationMs,
      tcId: id,
      tcName: '',
      outcome: 'pending',
      durationMs: 0,
    };
  }

  if (result.status === 'passed') {
    return {
      testTitle,
      testDurationMs,
      tcId: id,
      tcName: '',
      outcome: 'pass',
      durationMs: result.duration,
    };
  }

  return {
    testTitle,
    testDurationMs,
    tcId: id,
    tcName: '',
    outcome: 'fail',
    durationMs: result.duration,
    reason: failureReason(test.title, result),
  };
}

function normalizeTcId(
  tcId: string,
) {
  return tcId
    .trim()
    .toUpperCase()
    .replace(/_/g, '-');
}

/** 이미지 업로드 spec에서 runStep이 실제로 실행됐는지 */
function imageUploadSpecHadRunStep(
  test: TestCase,
  result: TestResult,
) {
  const { tcId } = parseStepTitle(test.title);
  const key = normalizeTcId(tcId);

  if (!key) {
    return false;
  }

  return executedRunSteps(result).has(key);
}

function executedRunSteps(
  result: TestResult | undefined,
) {
  const byId = new Map<string, TestStep>();

  if (!result) {
    return byId;
  }

  for (const step of walkSteps(result.steps)) {
    if (step.category !== 'test.step') {
      continue;
    }

    const {
      tcId,
    } = parseStepTitle(step.title);

    if (!tcId) {
      continue;
    }

    const normalizedId = normalizeTcId(tcId);

    if (byId.has(normalizedId)) {
      continue;
    }

    byId.set(normalizedId, step);
  }

  return byId;
}

function walkSteps(
  steps: TestStep[],
): TestStep[] {
  const all: TestStep[] = [];

  for (const step of steps) {
    all.push(step);
    all.push(...walkSteps(step.steps));
  }

  return all;
}

function softFailureReasons(
  result: TestResult | undefined,
) {
  const reasons = new Map<string, string>();

  if (!result) {
    return reasons;
  }

  for (const error of result.errors) {
    const text = stripAnsi(error.message ?? '');
    const parsed = parseSoftFailMessage(text);

    if (!parsed) {
      continue;
    }

    const { tcId, reasonLine } = parsed;

    if (reasons.has(tcId)) {
      reasons.set(
        tcId,
        clip(mergeFailureReportLines(reasons.get(tcId) ?? '', reasonLine)),
      );
      continue;
    }

    reasons.set(tcId, reasonLine);
  }

  return reasons;
}

function reasonFromError(
  tcId: string,
  message: string,
) {
  return failureReason(tcId, {
    errors: [{
      message,
    }],
  } as TestResult);
}

/*
 * 전부 PASS면 시나리오 한 줄만 남깁니다.
 * 아니면 FAIL·N/A TC만 tc_id | 이유로 붙입니다.
 */
function formatDetail(
  rows: TcRow[],
  allPassLabel: string,
  allPassDurationMs: number,
): string[] {
  if (rows.length === 0) {
    return [];
  }

  const groups = new Map<string, TcRow[]>();

  for (const row of rows) {
    const list = groups.get(row.testTitle) ?? [];
    list.push(row);
    groups.set(row.testTitle, list);
  }

  const failedRows = rows.filter(row => row.outcome === 'fail');
  const pendingRows = rows.filter(row => row.outcome === 'pending');
  const skippedRows = rows.filter(row => row.outcome === 'skip');
  const folderLabel = allPassLabel.replace(/\s*실행 결과$/, '');

  if (
    failedRows.length === 0
    && pendingRows.length === 0
    && skippedRows.length === 0
  ) {
    if (groups.size === 1) {
      const [testTitle, group] = [...groups.entries()][0];
      return [
        `[PASS] ${testTitle} | ${formatDuration(groupDuration(testTitle, group, folderLabel, allPassDurationMs))}`,
      ];
    }

    return [
      `[PASS] ${allPassLabel.replace(/\s*실행 결과$/, '')} | ${formatDuration(allPassDurationMs)}`,
    ];
  }

  const lines: string[] = [];

  for (const [testTitle, group] of groups) {
    const failed = group.filter(row => row.outcome === 'fail');
    const pending = group.filter(row => row.outcome === 'pending');
    const skipped = group.filter(row => row.outcome === 'skip');
    const durationMs = groupDuration(testTitle, group, folderLabel, allPassDurationMs);

    if (failed.length > 0) {
      if (lines.length > 0) {
        lines.push('');
      }
      lines.push(
        `[FAIL] ${testTitle} | ${formatDuration(durationMs)}`,
      );
      for (const row of failed) {
        const reason = row.reason ?? '오류 내용 없음';
        for (const line of reason.split(/\r?\n/)) {
          const trimmed = line.trim();
          if (!trimmed) {
            continue;
          }
          lines.push(
            trimmed.includes(' | ')
              ? `  ${trimmed}`
              : `  ${row.tcId} | ${trimmed}`,
          );
        }
      }
    }

    if (pending.length > 0) {
      if (lines.length > 0) {
        lines.push('');
      }
      lines.push(`[N/A] ${testTitle}`);
      for (const row of pending) {
        lines.push(
          row.tcName
            ? `  ${row.tcId} | ${row.tcName}`
            : `  ${row.tcId}`,
        );
      }
    }

    if (skipped.length > 0) {
      if (lines.length > 0) {
        lines.push('');
      }
      lines.push(`[SKIP] ${testTitle}`);
      for (const row of skipped) {
        lines.push(
          row.tcName
            ? `  ${row.tcId} | ${row.tcName}`
            : `  ${row.tcId}`,
        );
      }
    }
  }

  return lines;
}

function runTitle(tests: TestCase[]): string {
  const folders = new Set(tests.map(test => basename(dirname(test.location.file))));
  if (folders.size === 1) return `${[...folders][0]} 실행 결과`;
  return '테스트 실행 결과';
}

function displayTestTitle(test: TestCase): string {
  return contrabassCreateSummaryTitle(test.location.file)
    ?? wholeTestId(test);
}

function groupDuration(
  testTitle: string,
  group: TcRow[],
  folderLabel: string,
  wallClockMs: number,
): number {
  if (testTitle === folderLabel) {
    return wallClockMs;
  }

  return group[0]?.testDurationMs ?? 0;
}

function wholeTestId(test: TestCase): string {
  const match = `${test.title} ${basename(test.location.file)}`.match(/INT[-_]CON[-_](\d+)/i);
  return match ? `INT-CON-${match[1].padStart(3, '0')}` : test.title;
}

function wallClockDuration(
  tests: TestCase[],
): number {
  const results = tests
    .map(test => test.results.at(-1))
    .filter((result): result is TestResult => Boolean(result));

  if (results.length === 0) {
    return 0;
  }

  const start = Math.min(
    ...results.map(result => result.startTime.getTime()),
  );
  const end = Math.max(
    ...results.map(
      result => result.startTime.getTime() + result.duration,
    ),
  );

  return Math.max(0, end - start);
}

function rate(part: number, total: number): string {
  const percent = total === 0 ? 0 : (part / total) * 100;
  return `${percent.toFixed(1)}% (${part}/${total})`;
}

function summaryLine(label: string, value: string): string {
  const width = [...label].reduce((total, char) => total + (char.charCodeAt(0) > 255 ? 2 : 1), 0);
  return `${label}${' '.repeat(Math.max(1, 14 - width))}: ${value}`;
}

function formatDuration(ms: number): string {
  const totalSeconds = Math.max(0, Math.round(ms / 1000));
  const minutes = Math.floor(totalSeconds / 60);
  const seconds = totalSeconds % 60;
  return minutes === 0 ? `${seconds}초` : `${minutes}분 ${seconds}초`;
}

function failureReason(title: string, result: TestResult): string {
  const soft = softFailureReasons(result);
  const parsedId = normalizeTcId(parseStepTitle(title).tcId);
  const directId = normalizeTcId(title);
  const softReason = soft.get(parsedId)
    || soft.get(directId)
    || (soft.size === 1 ? [...soft.values()][0] : undefined);

  /*
   * TC 직후 ❌ 줄은 soft fail("tc_id | 원인")을 쓴다.
   * 원인 줄은 건너뛰므로, 먼저 기록된 Cloud View 타임아웃이 요약과 달라진다.
   */
  if (softReason) {
    return softReason;
  }

  const text = stripAnsi(result.errors.map(error => error.message ?? '').filter(Boolean).join('\n'));
  return clip(
    describeVisibilityFailure(text)
    ?? describeMatchFailure(text)
    ?? describeTextFailure(text)
    ?? describeEqualityFailure(text)
    ?? describeNetworkFailure(text)
    ?? firstPlainLine(title, text)
    ?? describeTimeoutFailure(text)
    ?? '오류 내용 없음',
  );
}

function describeVisibilityFailure(text: string): string | undefined {
  const matcher = text.match(/\.toBe(Visible|Hidden)\(\) failed/);
  if (!matcher) return undefined;

  const seconds = timeoutSeconds(text);
  const wait = seconds > 0 ? `${seconds}초 동안 ` : '';
  if (/noVNC_connect_button|name:\s*\/연결\|Connect\//.test(text)) {
    return `웹 콘솔에서 연결 버튼을 ${wait}찾지 못했습니다.`;
  }

  const target = locatorLabel(text);
  return matcher[1] === 'Hidden'
    ? `${target}이 ${wait}사라지지 않았습니다.`
    : `${target}을 ${wait}찾지 못했습니다.`;
}

function describeTextFailure(text: string): string | undefined {
  const matcher = text.match(/\.(toHaveText|toContainText)\(expected\)/);
  if (!matcher) return undefined;

  const expected = text.match(/Expected(?: string)?:\s*(.+)/)?.[1]?.trim();
  const received = text.match(/Received(?: string)?:\s*(.+)/)?.[1]?.trim();
  const seconds = timeoutSeconds(text);
  const wait = seconds > 0 ? `${seconds}초 안에 ` : '';
  const verb = matcher[1] === 'toContainText' ? '포함하지 않았습니다' : '일치하지 않았습니다';
  return `${wait}기대한 문구(${cleanValue(expected)})와 화면의 문구(${cleanValue(received)})가 ${verb}.`;
}

function describeEqualityFailure(text: string): string | undefined {
  if (!/\.to(?:Be|Equal)\(expected\)/.test(text)) return undefined;
  const expected = text.match(/^Expected:\s*(.+)$/m)?.[1]?.trim();
  const received = text.match(/^Received:\s*(.+)$/m)?.[1]?.trim();
  if (!expected || !received) return undefined;
  if (expected === 'true' && received === 'false') return undefined;
  if (expected === 'false' && received === 'true') return undefined;
  return `기대한 값(${cleanValue(expected)})과 실제 값(${cleanValue(received)})이 달랐습니다.`;
}

function describeNetworkFailure(text: string): string | undefined {
  if (text.includes('net::ERR_NETWORK_CHANGED')) {
    return '페이지 이동 중 네트워크 연결이 바뀌어 접속하지 못했습니다.';
  }
  return undefined;
}

function describeTimeoutFailure(text: string): string | undefined {
  const timeoutMs = text.match(/Test timeout of (\d+)ms exceeded/)?.[1];
  if (!timeoutMs) return undefined;
  const seconds = Math.round(Number(timeoutMs) / 1000);
  return seconds > 0 ? `제한 시간 ${seconds}초를 넘겼습니다.` : undefined;
}

function locatorLabel(text: string): string {
  const role = text.match(/getByRole\('(\w+)',\s*\{\s*name:\s*(?:\/([^/]+)\/|['"]([^'"]+)['"])/);
  if (role) return `${role[2] ?? role[3]} ${roleNoun(role[1])}`;
  const quoted = text.match(/getBy(?:Text|Placeholder|Label)\(\s*['"]([^'"]+)['"]/);
  if (quoted) return `"${quoted[1]}"`;
  return '화면에 보여야 할 요소';
}

function roleNoun(role: string): string {
  if (role === 'button') return '버튼';
  if (role === 'link') return '링크';
  if (role === 'checkbox') return '체크박스';
  if (role === 'tab') return '탭';
  return '요소';
}

function timeoutSeconds(text: string): number {
  const timeoutMs = text.match(/Timeout:\s*(\d+)ms/)?.[1]
    ?? text.match(/Test timeout of (\d+)ms exceeded/)?.[1]
    ?? text.match(/Timeout (\d+)ms exceeded/)?.[1];
  return timeoutMs ? Math.round(Number(timeoutMs) / 1000) : 0;
}

function cleanValue(value: string | undefined): string {
  return value?.replace(/^["']|["']$/g, '').trim() || '확인 불가';
}

function describeMatchFailure(text: string): string | undefined {
  if (!text.includes('toMatch(expected)')) return undefined;

  const patternRaw = text.match(/Expected pattern:\s*(.+)/)?.[1]?.trim();
  const receivedRaw = text.match(/Received string:\s*"([\s\S]*?)"/)?.[1] ?? '';
  const collapsed = receivedRaw.replace(/[·"]/g, ' ').replace(/\s+/g, ' ').trim();
  if (!patternRaw && !collapsed) return undefined;

  const name = collapsed.match(/[A-Za-z][A-Za-z0-9_.-]*/)?.[0];
  const status = collapsed.match(/\b(CREATING|AVAILABLE|ACTIVE|ERROR|FAILED|BUILD|DELETING|DOWNLOADING|QUEUED|SHUTOFF|REBOOT|RESIZE|VERIFY_RESIZE|DOWN)\b/)?.[1];
  const timeoutMs = text.match(/Test timeout of (\d+)ms exceeded/)?.[1]
    ?? text.match(/Timeout (\d+)ms exceeded/)?.[1];
  const seconds = timeoutMs ? Math.round(Number(timeoutMs) / 1000) : 0;
  const expected = patternRaw
    ?.replace(/^\/|\/[a-z]*$/g, '')
    .split('|')
    .join(' 또는 ');
  const wait = seconds > 0 ? `${seconds}초 안에 ` : '';
  const goal = expected ? `기대한 상태(${expected})` : '기대한 값';
  const last = status
    ? ` 마지막 상태: ${status}.`
    : collapsed
      ? ` 마지막 조회: ${collapsed.slice(0, 120)}.`
      : '';
  return `${name ? `${name}: ` : ''}${wait}${goal}가 되지 않았습니다.${last}`;
}

function firstPlainLine(title: string, message: string): string | undefined {
  return message
    .split('\n')
    .map(line => line.replace(/^Error:\s*/, '').trim())
    .find(line => (
      line
      && line !== title
      && !isStepTitleLine(line)
      && !isNoiseLine(line)
    ))
    ?.replace(/\s+/g, ' ');
}

/*
 * runStep soft fail 메시지의 첫 줄은 "tc_id | tc_name"이라
 * 실패 사유로 쓰면 FAIL 요약에 tc_id가 두 번 나옵니다.
 */
function isStepTitleLine(line: string): boolean {
  return /^(?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+)\s*\|/.test(line);
}

function isNoiseLine(line: string): boolean {
  return line.startsWith('at ')
    || line.startsWith('Call log')
    || line.startsWith('[원본 오류]')
    || line.startsWith('Locator:')
    || line.startsWith('- ')
    || /^expect\(/.test(line)
    || /^Expected(?:\s+pattern)?[: ]/.test(line)
    || /^Received(?:\s+string)?[: ]/.test(line)
    || /^(?:Test t|T)imeout\b/.test(line)
    || /^(?:getByRole|getByText|getByPlaceholder|getByLabel|locator)\(/.test(line)
    || line === 'element(s) not found';
}

function stripAnsi(text: string): string {
  return text.replace(/\u001b\[[0-9;]*m/g, '');
}

function parseSoftFailMessage(text: string):
  | { tcId: string; reasonLine: string }
  | undefined {
  /*
   * runStep soft fail: "tc_id | error 원인"
   * 삭제 실패는 `리소스 | 오류` 여러 줄일 수 있습니다.
   */
  const match = text.match(
    /^Error:\s*((?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+))\s*\|\s*([\s\S]+)/,
  ) ?? text.match(
    /^((?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+))\s*\|\s*([\s\S]+)/,
  );

  if (!match) {
    return undefined;
  }

  let inlineReason = match[2].trim();
  const expectIndex = inlineReason.indexOf('\n\nexpect(');
  if (expectIndex >= 0) {
    inlineReason = inlineReason.slice(0, expectIndex).trim();
  }
  const stackIndex = inlineReason.indexOf('\n    at ');
  if (stackIndex >= 0) {
    inlineReason = inlineReason.slice(0, stackIndex).trim();
  }

  const tcId = normalizeTcId(match[1]);
  const reasonLine = inlineReason
    ? clip(inlineReason)
    : reasonFromError(tcId, text);

  return { tcId, reasonLine };
}

function clip(text: string): string {
  if (text.includes('\n')) {
    return text
      .split(/\r?\n/)
      .map(line => {
        const singleLine = line.replace(/\s+/g, ' ').trim();
        return singleLine.length > 300
          ? `${singleLine.slice(0, 300)}…`
          : singleLine;
      })
      .join('\n');
  }

  const singleLine = text.replace(/\s+/g, ' ').trim();
  return singleLine.length > 300 ? `${singleLine.slice(0, 300)}…` : singleLine;
}
