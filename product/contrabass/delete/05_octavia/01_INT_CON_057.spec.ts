import { test } from '../../fixtures';
import { runStep } from '../../../../common/utils/actions';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
  requireIdsEnv,
} from '../../support/env';
import {
  CONTRABASS_MENU,
  deleteListResource,
  switchProject,
} from '../../utils';

const TC_TITLE = 'INT_CON_057 | Octavia 로드밸런서 및 백엔드 인스턴스 UI 삭제';

test(TC_TITLE, async ({ page }) => {
  test.setTimeout(30 * 60_000);
  await runStep(TC_TITLE, async () => {
    const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
    await switchProject(page, projectName);

    const instancePath = CONTRABASS_MENU.instance.pathPrefix;
    const lbPath = CONTRABASS_MENU.loadBalancer.pathPrefix;

    const deleteNamed = async (
      path: string,
      key: typeof IDS_KEYS[keyof typeof IDS_KEYS],
    ) => {
      const name = getIdsEnv(key);
      if (!name) return;
      await deleteListResource(page, path, name);
      removeIdsEnv(key);
    };

    await deleteNamed(instancePath, IDS_KEYS.OCTAVIA_INSTANCE1_NAME);
    await deleteNamed(instancePath, IDS_KEYS.OCTAVIA_INSTANCE2_NAME);
    await deleteNamed(lbPath, IDS_KEYS.OCTAVIA_LB_NAME);
    await deleteNamed(instancePath, IDS_KEYS.OCTAVIA_INSTANCE3_NAME);
    await deleteNamed(lbPath, IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME);
  });
});
