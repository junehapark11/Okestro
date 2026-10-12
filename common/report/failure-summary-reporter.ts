import { basename, dirname } from 'node:path';
import type {
  FullConfig,
  Reporter,
  Suite,
  TestCase,
  TestResult,
} from '@playwright/test/reporter';

/**
 * list 리포터가 통과/실패 수를 출력한 뒤에 TC별 결과와 성공률을 남긴다.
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

    const rows = tests.map(summarizeTest);
    const passed = rows.filter(row => row.outcome === 'pass');
    const failed = rows.filter(row => row.outcome === 'fail');
    const pending = rows.filter(row => row.outcome === 'pending');
    const finished = passed.length + failed.length;
    const slowest = [...passed, ...failed]
      .sort((left, right) => right.durationMs - left.durationMs)[0];
    const wallClockMs = finishedDuration(rows);

    const lines = [
      `════════════════ ${runTitle(tests)} ════════════════`,
      summaryLine('계획 TC', String(tests.length)),
      summaryLine('실행 완료', String(finished)),
      summaryLine('PASS', String(passed.length)),
      summaryLine('FAIL', String(failed.length)),
      summaryLine('미실행', String(pending.length)),
      summaryLine('TC 성공률', rate(passed.length, finished)),
      summaryLine('실행 완료율', rate(finished, tests.length)),
      summaryLine('총 수행 시간', formatDuration(wallClockMs)),
      '',
      ...rows.flatMap(formatRow),
      '',
      summaryLine('실패 TC', failed.map(row => row.id).join(', ') || '없음'),
      summaryLine(
        '가장 느린 TC',
        slowest ? `${slowest.id} (${formatDuration(slowest.durationMs)})` : '없음',
      ),
      '═══════════════════════════════════════════════════════',
    ];
    process.stdout.write(`\n${lines.join('\n')}\n`);
  }
}

type TestOutcome = 'pass' | 'fail' | 'pending';

type TestSummary = {
  id: string;
  outcome: TestOutcome;
  durationMs: number;
  reason?: string;
  startedAt?: number;
};

function summarizeTest(test: TestCase): TestSummary {
  const result = test.results.at(-1);
  const id = tcId(test);
  if (!result || result.status === 'skipped') {
    return { id, outcome: 'pending', durationMs: 0 };
  }
  if (result.status === 'passed') {
    return {
      id,
      outcome: 'pass',
      durationMs: result.duration,
      startedAt: result.startTime.getTime(),
    };
  }
  return {
    id,
    outcome: 'fail',
    durationMs: result.duration,
    startedAt: result.startTime.getTime(),
    reason: failureReason(test.title, result),
  };
}

function formatRow(row: TestSummary): string[] {
  if (row.outcome === 'pending') return [`[미실행] ${row.id}`];
  const mark = row.outcome === 'pass' ? 'PASS' : 'FAIL';
  const line = `[${mark}] ${row.id} | ${formatDuration(row.durationMs)}`;
  return row.reason ? [line, `       원인: ${row.reason}`] : [line];
}

function runTitle(tests: TestCase[]): string {
  const folders = new Set(tests.map(test => basename(dirname(test.location.file))));
  if (folders.size === 1) return `${[...folders][0]} 실행 결과`;
  return '테스트 실행 결과';
}

function tcId(test: TestCase): string {
  const match = `${test.title} ${basename(test.location.file)}`.match(/INT[-_]CON[-_](\d+)/i);
  return match ? `INT-CON-${match[1].padStart(3, '0')}` : test.title;
}

function finishedDuration(rows: TestSummary[]): number {
  const started = rows.filter(row => row.startedAt !== undefined);
  if (started.length === 0) return 0;
  const start = Math.min(...started.map(row => row.startedAt ?? 0));
  const end = Math.max(...started.map(row => (row.startedAt ?? 0) + row.durationMs));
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
      && !isNoiseLine(line)
    ))
    ?.replace(/\s+/g, ' ');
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
