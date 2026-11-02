import { test } from '../../fixtures';
import { detail, resource, step } from '../../../../common/log/contrabass-run-log';
import { runStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
} from '../../support/env';
import { CONTRABASS_MENU, openContrabassMenuList } from '../../ui/menu';
import { optionalRow } from '../../ui/table';
import { deleteListResource } from '../../support/delete';
import type { Page } from '@playwright/test';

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

const TC_TITLE = 'INT-CON-057 | Octavia 로드밸런서 및 백엔드 인스턴스 UI 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {

    const instancePath = CONTRABASS_MENU.instance.pathPrefix;
    const lbPath = CONTRABASS_MENU.loadBalancer.pathPrefix;

    const namedTargets = [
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
      await step(stepIndex, total, `${target.label} 삭제`, async () => {
        detail({ name });
        const deleted = await deleteListResource(page, target.path, name);
        resource(deleted ? 'DELETED' : 'SKIPPED', target.type, name);
        if (!deleted) detail({ result: '목록에 없음 — 건너뜀' });
      });
      removeIdsEnv(target.key);
    }

    // scale 인스턴스와 스케일 아웃 ASG 인스턴스는 임계치 로드밸런서를 지운 뒤 마지막에 지운다(남아 있으면 다시 생성될 수 있음).
    if (scaleName) {
      await step(total, total, 'scale·ASG 인스턴스 삭제', async () => {
        const names = await findScaleInstanceNames(page, scaleName);
        console.log(`[INT-CON-057] scale·ASG 인스턴스 ${names.length}개: ${names.join(', ') || '없음'}`);
        detail({ names: names.join(', ') || '목록에 없음 — 건너뜀' });
        if (names.length === 0) resource('SKIPPED', 'instance', scaleName);
        for (const name of names) {
          await deleteListResource(page, instancePath, name);
          resource('DELETED', 'instance', name);
          console.log(`[INT-CON-057] 인스턴스 삭제 완료: ${name}`);
        }
      });
      removeIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
    }
  });
});
