/*
 * 증적 파일명에 붙일 "지금 실행 중인 TC ID"를 기억합니다.
 *
 * runStep이 TC 제목에서 TC ID를 뽑아 push하고, 본문이 끝나면 pop합니다.
 * runStep 밖(테스트 teardown의 실패 캡처 등)에서는 테스트 제목에서 TC ID를 읽습니다.
 */
import type { TestInfo } from '@playwright/test';

const TC_ID_IN_TITLE = /^\s*(INT[-_][A-Z0-9]+[-_]\d+|DEL[-_]\d+)\s*(?:\||$)/i;

const stacks = new Map<string, string[]>();

function testKey(
  testInfo: TestInfo,
) {
  return testInfo.testId;
}

export function tcIdFromTitle(
  title: string,
): string {
  return title.match(TC_ID_IN_TITLE)?.[1]?.trim() ?? '';
}

export function pushCurrentTcId(
  testInfo: TestInfo,
  tcId: string,
): number {
  const key = testKey(testInfo);
  const stack = stacks.get(key) ?? [];

  stack.push(tcId);
  stacks.set(key, stack);

  return stack.length;
}

export function popCurrentTcId(
  testInfo: TestInfo,
  depth: number,
): void {
  const key = testKey(testInfo);
  const stack = stacks.get(key);

  if (!stack) return;

  stack.length = Math.max(0, depth - 1);

  if (stack.length === 0) stacks.delete(key);
}

export function currentTcId(
  testInfo: TestInfo,
): string {
  const stack = stacks.get(testKey(testInfo)) ?? [];

  for (let index = stack.length - 1; index >= 0; index -= 1) {
    const tcId = stack[index]?.trim();

    if (tcId) return tcId;
  }

  return tcIdFromTitle(testInfo.title);
}
