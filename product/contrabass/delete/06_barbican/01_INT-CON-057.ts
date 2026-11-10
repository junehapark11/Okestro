import type { Page } from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { getIdsEnv, IDS_KEYS, removeIdsEnv, saveIdsEnv, TEST_ENV } from '../../support/env';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteListResource, type DeleteResourceOptions } from '../../support/delete';
import { switchContrabassProject } from '../../support/project';
import { CONTRABASS_MENU } from '../../ui/menu';

/** SSL 전용 LB → 인증서 → VM 순서로 삭제하며 사전조건·Octavia 자원은 보존한다. */
export async function deleteSslResources(page: Page): Promise<void> {
  await switchContrabassProject(page, TEST_ENV.projectName);
  const targets = [
    { menu: CONTRABASS_MENU.loadBalancer, key: IDS_KEYS.BARBICAN_LB_NAME, kind: 'load_balancer' },
    { menu: CONTRABASS_MENU.sslCertificate, key: IDS_KEYS.BARBICAN_CERTIFICATE_NAME, kind: 'ssl_certificate' },
    { menu: CONTRABASS_MENU.instance, key: IDS_KEYS.BARBICAN_INSTANCE1_NAME, kind: 'instance' },
    { menu: CONTRABASS_MENU.instance, key: IDS_KEYS.BARBICAN_INSTANCE2_NAME, kind: 'instance' },
  ].flatMap(target => {
    const name = getIdsEnv(target.key);
    const names = target.key === IDS_KEYS.BARBICAN_CERTIFICATE_NAME
      ? [...new Set([...(getIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES') ?? '').split(','), name ?? ''].filter(Boolean))]
      : name ? [name] : [];
    return names.map(name => ({ ...target, name }));
  });
  const failures: DeleteFailure[] = [];
  let lbDeleted = true;
  for (const [index, target] of targets.entries()) {
    const { menu, key, kind, name } = target;
    if (key === IDS_KEYS.BARBICAN_CERTIFICATE_NAME && !lbDeleted) {
      resource('SKIPPED', kind, name);
      failures.push({ name, envKey: key, detail: 'SSL 로드밸런서 삭제 실패로 인증서 삭제를 건너뜁니다.' });
      continue;
    }
    try {
      await step(index + 1, targets.length, `${menu.item} 삭제`, async () => {
        detail({ name, project: TEST_ENV.projectName });
        const options: DeleteResourceOptions = kind === 'instance'
          ? { confirmationCheckbox: /부트 볼륨.*함께 삭제|Delete.*boot volume/i }
          : {};
        const deleted = await deleteListResource(page, menu.pathPrefix, name, options);
        resource(deleted ? 'DELETED' : 'SKIPPED', kind, name);
        if (!deleted) detail({ result: '목록에 없음 — 건너뜀' });
        if (getIdsEnv(key) === name) removeIdsEnv(key);
        if (key === IDS_KEYS.BARBICAN_CERTIFICATE_NAME) {
          const remaining = (getIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES') ?? '').split(',').filter(value => value && value !== name);
          if (remaining.length) saveIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES', remaining.join(','));
          else removeIdsEnv('PW_BARBICAN_CERTIFICATE_NAMES');
        }
        if (key === IDS_KEYS.BARBICAN_LB_NAME) removeIdsEnv(IDS_KEYS.BARBICAN_LB_VIP);
      });
    } catch (error) {
      if (page.isClosed()) throw error;
      if (key === IDS_KEYS.BARBICAN_LB_NAME) lbDeleted = false;
      failures.push({ name, envKey: key, detail: error instanceof Error ? error.message : String(error) });
    }
  }
  if (targets.length === 0) detail({ result: '삭제할 SSL 전용 자원이 ids.env에 없습니다.' });
  if (failures.length) throw deleteFailuresError(failures);
}
