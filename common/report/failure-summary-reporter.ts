import { readFileSync } from 'node:fs';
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
} from './write-steps-xlsx';

/* common/utils/ui.mjs 의 LINE_WIDTH 와 동일. .mjs import는 TS 타입 오류가 나서 여기서 맞춤. */
const LINE_WIDTH = 110;

/**
 * list 리포터가 통과/실패 수를 출력한 뒤에 TC별 결과와 성공률을 남긴다.
 * Viola/Contrabass 공통: runStep(tc_id | tc_name) 기준으로 집계하고,
 * 상세는 실패·Not Run만 보여 주며 전부 PASS면 한 줄만 출력한다.
 * 테스트 수행 중에는 출력하지 않는다.
 */
export default class FailureSummaryReporter implements Reporter {
  private suite: Suite | undefined;

  onBegin(_config: FullConfig, suite: Suite): void {
    this.suite = suite;
  }

  onEnd(): void {
    const tests = this.suite?.allTests() ?? [];
    if (tests.length === 0) return;

    const rows = buildTcRows(tests);
    const passed = rows.filter(row => row.outcome === 'pass');
    const failed = rows.filter(row => row.outcome === 'fail');
    const notRun = rows.filter(row => row.outcome === 'pending');
    const finished = passed.length + failed.length;
    const wallClockMs = wallClockDuration(tests);

    const border = '═'.repeat(LINE_WIDTH);
    const detailRows = formatDetail(rows, runTitle(tests), wallClockMs);
    const lines = [
      titledBorder(runTitle(tests)),
      summaryLine('총 Test Case', String(rows.length)),
      '',
      summaryLine('PASS', String(passed.length)),
      summaryLine('FAIL', String(failed.length)),
      summaryLine('Not Run', String(notRun.length)),
      '',
      summaryLine('TC 성공률', rate(passed.length, finished)),
      summaryLine('실행 완료율', rate(finished, rows.length)),
      summaryLine('총 수행 시간', formatDuration(wallClockMs)),
      '',
      ...detailRows,
      border,
    ];
    process.stdout.write(`\n${lines.join('\n')}\n`);
  }
}

/*
 * 터미널에서 한글 등은 글자 1개가 폭 2라서,
 * string.length 대신 표시 폭으로 맞춰 구분선 길이를 맞춥니다.
 */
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

type TestOutcome = 'pass' | 'fail' | 'pending';

type PlannedTc = {
  tcId: string;
  tcName: string;
  title: string;
};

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

function isViolaDeleteSpec(
  file: string,
) {
  return file
    .replaceAll('\\', '/')
    .includes('/product/viola/viola-common/delete/delete.spec.ts');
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

    const planned = plannedRunSteps(test.location.file);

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
          outcome: 'pending',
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

function plannedRunSteps(
  file: string,
): PlannedTc[] {
  let source = '';

  try {
    source = readFileSync(file, 'utf8');
  } catch {
    return [];
  }

  const constants = new Map<string, string>();

  for (const match of source.matchAll(
    /const\s+([A-Z_][A-Z0-9_]*)\s*=\s*(['"`])([^'"`]+)\2/g,
  )) {
    constants.set(match[1], match[3]);
  }

  const titles: string[] = [];

  for (const match of source.matchAll(
    /runStep\(\s*(?:([A-Z_][A-Z0-9_]*)|(['"`])([^'"`]+)\2)/g,
  )) {
    const title = match[1]
      ? constants.get(match[1])
      : match[3];

    if (title) {
      titles.push(title);
    }
  }

  return titlesToPlanned(titles);
}

function titlesToPlanned(
  titles: string[],
): PlannedTc[] {
  const planned: PlannedTc[] = [];
  const seen = new Set<string>();

  for (const title of titles) {
    const {
      tcId,
      tcName,
    } = parseStepTitle(title);

    if (!isReportableTcStep(tcId, tcName)) {
      continue;
    }

    const normalizedId = normalizeTcId(tcId);

    if (seen.has(normalizedId)) {
      continue;
    }

    seen.add(normalizedId);
    planned.push({
      tcId: normalizedId,
      tcName,
      title,
    });
  }

  return planned;
}

function normalizeTcId(
  tcId: string,
) {
  return tcId
    .trim()
    .toUpperCase()
    .replace(/_/g, '-');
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
    /*
     * runStep soft fail: "tc_id | error 원인"
     * 같은 줄에 붙은 원인을 우선 사용합니다.
     */
    const match = text.match(
      /^Error:\s*((?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+))\s*\|\s*(.+)$/m,
    ) ?? text.match(
      /^((?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+))\s*\|\s*(.+)$/m,
    );

    if (!match) {
      continue;
    }

    const tcId = normalizeTcId(match[1]);

    if (reasons.has(tcId)) {
      continue;
    }

    const inlineReason = match[2]?.trim();

    reasons.set(
      tcId,
      inlineReason
        ? clip(inlineReason)
        : reasonFromError(tcId, text),
    );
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
 * Viola/Contrabass 공통.
 * 전부 PASS면 한 줄만 남기고,
 * 실패/Not Run이 있으면 PASS는 생략한 채 상세만 붙입니다.
 */
function formatDetail(
  rows: TcRow[],
  allPassLabel: string,
  allPassDurationMs: number,
): string[] {
  const groups = new Map<string, TcRow[]>();

  for (const row of rows) {
    const list = groups.get(row.testTitle) ?? [];
    list.push(row);
    groups.set(row.testTitle, list);
  }

  const failedRows = rows.filter(row => row.outcome === 'fail');
  const pendingRows = rows.filter(row => row.outcome === 'pending');

  if (failedRows.length === 0 && pendingRows.length === 0) {
    if (groups.size === 1) {
      const [testTitle, group] = [...groups.entries()][0];
      return [
        `[PASS] ${testTitle} | ${formatDuration(group[0]?.testDurationMs ?? 0)}`,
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
    const durationMs = group[0]?.testDurationMs ?? 0;

    if (failed.length > 0) {
      if (lines.length > 0) {
        lines.push('');
      }
      lines.push(
        `[FAIL] ${testTitle} | ${formatDuration(durationMs)}`,
      );
      for (const row of failed) {
        lines.push(
          `  ${row.tcId} | ${row.reason ?? '오류 내용 없음'}`,
        );
      }
    }

    if (pending.length > 0) {
      if (lines.length > 0) {
        lines.push('');
      }
      lines.push(`[Not Run] ${testTitle}`);
      for (const row of pending) {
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

const RUN_ACTION_LABELS: Record<string, string> = {
  create: '생성',
  delete: '삭제',
};

function scenarioRunLabel(file: string): string {
  const scenario = basename(dirname(file));
  const action = RUN_ACTION_LABELS[basename(dirname(dirname(file)))];
  return action ? `${scenario} ${action}` : scenario;
}

function runTitle(tests: TestCase[]): string {
  const labels = new Set(tests.map(test => scenarioRunLabel(test.location.file)));
  if (labels.size === 1) return `${[...labels][0]} 실행 결과`;
  return '테스트 실행 결과';
}

function displayTestTitle(test: TestCase): string {
  return wholeTestId(test);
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

function clip(text: string): string {
  const singleLine = text.replace(/\s+/g, ' ').trim();
  return singleLine.length > 300 ? `${singleLine.slice(0, 300)}…` : singleLine;
}
