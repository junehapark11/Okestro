/*
 * Viola TC 안의 세부 단계 한 줄을 Contrabass step 로그와 같은 형식으로 남깁니다.
 * 시나리오 파일은 순서, 전체 개수, 단계 이름, 실행만 넘깁니다.
 */

const WIDE_CHAR = /[\u1100-\u115F\u2329\u232A\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE19\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]/;

function displayWidth(
  text: string,
) {
  let width = 0;

  for (const char of text) {
    width += WIDE_CHAR.test(char) ? 2 : 1;
  }

  return width;
}

function clock(
  date = new Date(),
) {
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');

  return `${hour}:${minute}:${second}`;
}

function formatDuration(
  ms: number,
) {
  const seconds = Math.max(0, ms) / 1000;

  if (seconds < 60) {
    return `${seconds.toFixed(1)}s`;
  }

  const minutes = Math.floor(seconds / 60);
  const rest = Math.round(seconds - minutes * 60);

  return `${minutes}m ${String(rest).padStart(2, '0')}s`;
}

function oneLine(
  error: unknown,
) {
  const text = error instanceof Error
    ? error.message
    : String(error);

  return text
    .split(/\r?\n/)
    .map(line => line.trim())
    .find(Boolean)
    ?? '원인을 확인하지 못했습니다';
}

function formatStepLine(
  index: number,
  total: number,
  desc: string,
  ok: boolean,
  elapsedMs: number,
) {
  const progress = total > 0 ? `${index}/${total}` : String(index);
  const label = `[STEP ${progress}] ${desc}`;
  const dots = Math.max(2, 42 - displayWidth(label));
  const mark = ok ? '✅' : '❌';

  return `${clock()}  ${label} ${'.'.repeat(dots)} ${mark} ${formatDuration(elapsedMs)}`;
}

export async function step<T>(
  index: number,
  total: number,
  desc: string,
  action: () => Promise<T>,
): Promise<T> {
  const started = Date.now();

  try {
    const value = await action();
    process.stdout.write(`${formatStepLine(index, total, desc, true, Date.now() - started)}\n`);
    return value;
  } catch (error) {
    const elapsed = Date.now() - started;
    const message = oneLine(error).slice(0, 180);
    process.stdout.write(`${formatStepLine(index, total, desc, false, elapsed)}\n`);
    process.stdout.write(`             └ ${message}\n`);
    throw error;
  }
}
