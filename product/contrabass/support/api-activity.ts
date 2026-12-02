import type { Page, Request } from '@playwright/test';

/*
 * 생성 화면은 열린 뒤 프로젝트·서브넷 같은 목록을 비동기로 불러와 필수 항목을 채운다.
 * 그 조회가 끝나기 전에 [생성]을 누르면 필수값 검증에 막히거나(013·006) 빈 값으로 요청이 나간다(027 HTTP 500).
 * 페이지의 Contrabass 조회(GET) 요청을 추적해, 제출 직전에 "지금 화면"에서 시작한 조회가 끝났는지 확인한다.
 * 이전 화면(예: 인스턴스 목록)이 보낸 조회는 생성 폼과 관계없으므로 기다리지 않는다(2026-12-02 PS 환경에서
 * 목록 조회 compute/servers가 늦어 생성마다 대기하던 문제).
 */

/** 진행 중인 조회 → 시작할 때의 화면 주소(pathname) */
const pendingReads = new WeakMap<Page, Map<Request, string>>();

function currentPath(page: Page): string {
  try {
    return new URL(page.url()).pathname;
  } catch {
    return '';
  }
}

function isContrabassRead(request: Request): boolean {
  if (request.method() !== 'GET') return false;
  if (request.resourceType() !== 'xhr' && request.resourceType() !== 'fetch') return false;
  const url = request.url();
  if (!/\/v1\/contrabass\//.test(url)) return false;
  // 알림 스트림(event/alert-center/stream/sse)처럼 계속 열려 있는 연결은 끝나지 않으므로 제외한다.
  if (/\/stream(?:\/|\?|$)|\/sse(?:\/|\?|$)/.test(url)) return false;
  return !/text\/event-stream/i.test(request.headers().accept ?? '');
}

/** 로그인 전에 한 번 호출한다. 같은 페이지에 다시 호출해도 한 번만 붙는다. */
export function trackContrabassReads(page: Page): void {
  if (pendingReads.has(page)) return;
  const pending = new Map<Request, string>();
  pendingReads.set(page, pending);
  page.on('request', request => {
    if (isContrabassRead(request)) pending.set(request, currentPath(page));
  });
  const settle = (request: Request) => {
    pending.delete(request);
  };
  page.on('requestfinished', settle);
  page.on('requestfailed', settle);
}

function readName(request: Request): string {
  return new URL(request.url()).pathname.replace(/^.*\/v1\/contrabass\/(?:admin\/)?/, '');
}

/**
 * 지금 화면에서 시작해 진행 중인 조회가 모두 끝날 때까지 기다린다. 이후에 새로 시작되는 조회는 기다리지 않는다(주기 조회로 끝없이 대기하지 않게).
 * 기한(15초) 안에 끝나지 않으면 남은 조회 이름을 로그로 남기고 진행한다(이전 동작과 같아지며, 뒤 단계 실패 원인을 로그로 찾을 수 있다).
 * 기한을 넘긴 조회는 추적에서 빼서 다음 제출에서 같은 조회를 다시 기다리지 않게 한다.
 */
export async function waitForContrabassReads(page: Page, timeout = 15_000): Promise<void> {
  const pending = pendingReads.get(page);
  if (!pending || pending.size === 0) return;
  const path = currentPath(page);
  const waitingFor = [...pending].filter(([, startedAt]) => startedAt === path).map(([request]) => request);
  if (waitingFor.length === 0) return;
  const deadline = Date.now() + timeout;
  while (waitingFor.some(request => pending.has(request))) {
    if (Date.now() >= deadline) {
      const stuck = waitingFor.filter(request => pending.has(request));
      for (const request of stuck) pending.delete(request);
      console.log(
        ` >> 생성 버튼을 누르기 전, 이 화면의 조회(${stuck.map(readName).join(', ')})가 `
        + `${timeout / 1000}초 안에 끝나지 않아 기다리지 않고 진행합니다.`,
      );
      return;
    }
    await page.waitForTimeout(200);
  }
  // 응답을 받은 뒤 화면이 값을 그릴 시간을 준다(프레임이 멈춰도 1초 넘게 막지 않는다).
  await Promise.race([
    page.evaluate(() => new Promise<void>(resolve => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    })).catch(() => undefined),
    new Promise<void>(resolve => setTimeout(resolve, 1_000)),
  ]);
  await page.waitForTimeout(300);
}
