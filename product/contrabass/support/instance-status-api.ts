import type { Page } from '@playwright/test';
import { progress } from '../../../common/logging/contrabass-run-log';
import { CONTRABASS_MENU } from '../ui/menu';
import { extendContrabassSessionIfPrompted, recoverContrabassSession } from './auth';
import { captureListHeaders, fetchNamedRecordsFresh } from './list-api';
import { switchContrabassProject } from './project';

const SERVER_LIST_API = '/v1/contrabass/admin/compute/servers';
const POWER_STATE_LABELS: Readonly<Partial<Record<string, string>>> = {
  '0': 'NOSTATE',
  '1': 'RUNNING',
};
const INSTANCE_FAILED_STATUS = /^(ERROR|FAILED|오류|실패)$/;

async function openInstanceStatusReader(page: Page, projectName: string) {
  const capture = () => captureListHeaders(page, CONTRABASS_MENU.instance.pathPrefix, SERVER_LIST_API, projectName);
  const recover = async () => {
    await recoverContrabassSession(page, { force: true });
    await switchContrabassProject(page, projectName);
  };
  if (new URL(page.url()).pathname.includes('/login')) await recover();
  await extendContrabassSessionIfPrompted(page);
  await switchContrabassProject(page, projectName);
  let headers = await capture();
  const projectId = headers['x-project-id'];
  const providerId = headers['x-provider-id'];
  if (!projectId) throw new Error('인스턴스 상태 조회에 필요한 프로젝트 ID를 확인하지 못했습니다.');

  const recapture = async () => {
    if (new URL(page.url()).pathname.includes('/login')) await recover();
    const fresh = await capture();
    if (fresh['x-project-id'] !== projectId || fresh['x-provider-id'] !== providerId) {
      throw new Error('인증 복구 후 인스턴스 목록의 공급자 또는 프로젝트 범위가 달라졌습니다.');
    }
    return fresh;
  };

  return async () => {
    if (new URL(page.url()).pathname.includes('/login')) headers = await recapture();
    await extendContrabassSessionIfPrompted(page);
    const fetched = await fetchNamedRecordsFresh(page, SERVER_LIST_API, headers, recapture, recover);
    headers = fetched.headers;
    return fetched.records;
  };
}

/** 같은 프로젝트의 한 목록 응답에서 이번에 요청한 VM의 상태를 모두 확인한다. */
export async function waitForInstancesReadyByApi(
  page: Page,
  instanceNames: readonly string[],
  projectName: string,
  { allowFailedInstances = false } = {},
): Promise<string[]> {
  const names = [...new Set(instanceNames)];
  if (!names.length) return [];

  const deadline = Date.now() + 10 * 60_000;
  const interval = 10_000;
  const readRecords = await openInstanceStatusReader(page, projectName);
  let summary = '';
  while (Date.now() < deadline) {
    const records = await readRecords();
    const states = names.map(name => {
      const record = records.find(item => item.name === name);
      return { name, ...readInstancePowerStatus(record) };
    });
    const lines = states.map(({ name, status, power }) => `${name}: ${status || '목록에 없음'} / ${power || '—'}`);
    const ready = states.filter(({ status, power }) => status === 'ACTIVE' && power === 'RUNNING');
    const failed = states.filter(({ status }) => INSTANCE_FAILED_STATUS.test(status));
    const completed = ready.length + (allowFailedInstances ? failed.length : 0);
    const nextSummary = lines.join('\n');
    if (nextSummary !== summary) {
      progress(`인스턴스 생성 확인: ${completed}/${names.length} 완료`, lines);
      summary = nextSummary;
    }
    if (!allowFailedInstances && (failed.length || states.some(({ status }) => status === 'NOSTATE'))) {
      throw new Error(`인스턴스 생성 실패\n${summary}`);
    }
    if (completed === names.length) return ready.map(({ name }) => name);
    const remaining = deadline - Date.now();
    if (remaining > 0) await page.waitForTimeout(Math.min(interval, remaining));
  }
  const expected = allowFailedInstances ? 'ACTIVE / RUNNING 또는 생성 실패' : 'ACTIVE / RUNNING';
  throw new Error(`인스턴스 전체가 10분 안에 ${expected} 상태에 도달하지 못했습니다.\n${summary}`);
}

function readInstancePowerStatus(record: Record<string, unknown> | undefined) {
  const status = String(record?.status ?? '').trim().toUpperCase();
  const power = String(record?.osExtStsPowerState ?? '').trim().toUpperCase();
  return { status, power: POWER_STATE_LABELS[power] ?? power };
}

type MigrationInstance = { id: string; name: string };

export async function waitForInstancesMigratedByApi(
  page: Page,
  instances: readonly MigrationInstance[],
  projectName: string,
  { sourceHost, targetHost, timeout }: { sourceHost: string; targetHost?: string; timeout: number },
): Promise<Map<string, string>> {
  const deadline = Date.now() + timeout;
  const readRecords = await openInstanceStatusReader(page, projectName);
  let summary = '';
  while (Date.now() < deadline) {
    const records = await readRecords();
    const readyHosts = new Map<string, string>();
    let hasFailedInstance = false;
    const lines = instances.map(({ id, name }) => {
      const record = records.find(item => item.id === id);
      if (!record) return `${name}: 목록에 없음`;
      const { status, power } = readInstancePowerStatus(record);
      if (INSTANCE_FAILED_STATUS.test(status)) hasFailedInstance = true;
      const host = String(record.osExtSrvAttrHost ?? '').trim();
      const task = String(record.osExtStsTaskState ?? '').trim();
      const hostChanged = host && !/^[-—]+$/.test(host) && host !== sourceHost;
      if (status === 'ACTIVE' && power === 'RUNNING' && hostChanged && (!targetHost || host === targetHost)) {
        readyHosts.set(id, host);
      }
      return `${name}: 현재 호스트 ${host || '—'}, 상태 ${status || '—'} / ${power || '—'}, 진행 중 작업 ${task || '없음'}`;
    });
    const nextSummary = lines.join('\n');
    if (nextSummary !== summary) {
      progress(`인스턴스 마이그레이션 확인: ${readyHosts.size}/${instances.length} 완료`, lines);
      summary = nextSummary;
    }
    if (hasFailedInstance) throw new Error(`인스턴스 마이그레이션 중 오류 상태가 되었습니다.\n${summary}`);
    if (readyHosts.size === instances.length) return readyHosts;
    const remaining = deadline - Date.now();
    if (remaining > 0) await page.waitForTimeout(Math.min(30_000, remaining));
  }
  const destination = targetHost ?? `${sourceHost} 이외의 호스트`;
  throw new Error(
    `인스턴스가 ${Math.round(timeout / 60_000)}분 안에 마이그레이션을 마치지 못했습니다(목표: ${destination}에서 ACTIVE / RUNNING).\n${summary}`,
  );
}
