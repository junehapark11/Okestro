import { type Page } from '@playwright/test';

import { detail, resource as logResource, step } from '../../../../common/logging/contrabass-run-log';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteListResource } from '../../support/delete';
import { getIdsEnv, IDS_KEYS, removeIdsEnv } from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { optionalRow } from '../../ui/table';

type IdKey = typeof IDS_KEYS[keyof typeof IDS_KEYS];

/**
 * 인스턴스 목록에서 scale 인스턴스 이름으로 검색해 나오는 인스턴스 이름을 모두 찾는다.
 * 스케일 아웃 ASG 인스턴스는 "{scale 인스턴스 이름}-asg-01" 형식이라 scale 인스턴스와 함께 검색된다.
 */
async function findScaleInstanceNames(page: Page, scaleName: string): Promise<string[]> {
  await openContrabassMenuList(page, CONTRABASS_MENU.instance);
  if (!await optionalRow(page, scaleName)) return [];
  const pattern = new RegExp(`${scaleName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}[\\w-]*`, 'g');
  const texts = await page.locator('tbody tr.ant-table-row').filter({ hasText: scaleName }).allInnerTexts();
  /*
   * 삭제 확인은 "이름이 들어간 행이 사라졌는지"로 하므로, scale 인스턴스를 먼저 지우면
   * 이름이 포함된 ASG 인스턴스 행이 남아 있어 사라지지 않은 것으로 보고 끝까지 기다린다.
   * 그래서 이름이 긴 ASG 인스턴스부터 지우고 scale 인스턴스를 마지막에 지운다.
   */
  return [...new Set(texts.flatMap(text => text.match(pattern) ?? []))]
    .sort((left, right) => right.length - left.length || right.localeCompare(left));
}

function failureDetail(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export async function deleteOctaviaResources(page: Page): Promise<void> {
  const instancePath = CONTRABASS_MENU.instance.pathPrefix;
  const lbPath = CONTRABASS_MENU.loadBalancer.pathPrefix;
  const tracked = [
    IDS_KEYS.OCTAVIA_INSTANCE1_NAME,
    IDS_KEYS.OCTAVIA_INSTANCE2_NAME,
    IDS_KEYS.OCTAVIA_LB_NAME,
    IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME,
    IDS_KEYS.OCTAVIA_INSTANCE3_NAME,
  ];
  if (!tracked.some(key => getIdsEnv(key))) {
    throw new Error('삭제할 Octavia 자원 이름이 ids.env에 없습니다. Octavia 생성 시나리오를 먼저 실행하세요.');
  }

  const failures: DeleteFailure[] = [];
  const namedTargets: { label: string; type: string; path: string; key: IdKey }[] = [
    { label: '백엔드 인스턴스 lb1', type: 'instance', path: instancePath, key: IDS_KEYS.OCTAVIA_INSTANCE1_NAME },
    { label: '백엔드 인스턴스 lb2', type: 'instance', path: instancePath, key: IDS_KEYS.OCTAVIA_INSTANCE2_NAME },
    { label: '라운드 로빈 로드밸런서', type: 'load_balancer', path: lbPath, key: IDS_KEYS.OCTAVIA_LB_NAME },
    { label: '임계치 로드밸런서', type: 'load_balancer', path: lbPath, key: IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME },
  ].filter(target => getIdsEnv(target.key));
  const scaleName = getIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
  const total = namedTargets.length + (scaleName ? 1 : 0);
  let stepIndex = 0;

  for (const target of namedTargets) {
    const name = getIdsEnv(target.key)!;
    stepIndex += 1;
    try {
      await step(stepIndex, total, `${target.label} 삭제`, async () => {
        detail({ name });
        const deleted = await deleteListResource(page, target.path, name);
        logResource(deleted ? 'DELETED' : 'SKIPPED', target.type, name);
        if (!deleted) detail({ result: '목록에 없음 — 건너뜀' });
      });
      removeIdsEnv(target.key);
      console.log(`[Octavia 삭제] ${target.label} 삭제 완료: ${name}`);
    } catch (error) {
      failures.push({ name, detail: failureDetail(error) });
    }
  }

  // scale 인스턴스와 스케일 아웃 ASG 인스턴스는 임계치 로드밸런서를 지운 뒤 마지막에 지운다(남아 있으면 다시 생성될 수 있음).
  if (scaleName) {
    try {
      let scaleFailed = false;
      await step(total, total, 'scale·ASG 인스턴스 삭제', async () => {
        const names = await findScaleInstanceNames(page, scaleName);
        console.log(`[Octavia 삭제] scale·ASG 인스턴스 ${names.length}개: ${names.join(', ') || '없음'}`);
        detail({ names: names.join(', ') || '목록에 없음 — 건너뜀' });
        if (names.length === 0) logResource('SKIPPED', 'instance', scaleName);
        for (const name of names) {
          try {
            await deleteListResource(page, instancePath, name);
            logResource('DELETED', 'instance', name);
            console.log(`[Octavia 삭제] 인스턴스 삭제 완료: ${name}`);
          } catch (error) {
            scaleFailed = true;
            failures.push({ name, detail: failureDetail(error) });
          }
        }
      });
      if (!scaleFailed) removeIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
    } catch (error) {
      failures.push({ name: scaleName, detail: failureDetail(error) });
    }
  }

  if (failures.length) {
    throw deleteFailuresError(failures);
  }
}
