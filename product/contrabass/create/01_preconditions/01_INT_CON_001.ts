import {
  expect,
  type Locator,
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import {
  IDS_KEYS,
  saveIdsEnv,
} from '../../support/env';
import {
  assertContrabassResponse,
  clickListCreate,
  fillNumberByLabel,
  fillPlaceholder,
  numberInputByLabel,
  openContrabassList,
  openRowAction,
  submitCreateForm,
  switchProject,
  waitForContrabassListReady,
  waitForCreateSurface,
} from '../../utils';

export async function ensureProjectQuotaUnlimited(
  page: Page,
  projectName: string,
  testInfo: TestInfo,
): Promise<void> {
  await openMenuGroup(page, '관리');
  await clickMenuItem(page, '프로젝트');
  await waitForContrabassListReady(page);

  let projectRow = page.locator('tbody tr').filter({
    has: page.getByText(projectName, { exact: true }),
  }).first();

  await page.getByPlaceholder(/항목 이름|Please enter|입력/).first().fill(projectName);
  await page.keyboard.press('Enter');
  await waitForContrabassListReady(page);
  let exists = await projectRow.count() > 0;

  if (!exists) {
    await openContrabassList(page, '/contrabass/management/project');
    await clickListCreate(page);
    const surface = await waitForCreateSurface(page, /프로젝트 생성|Create Project/);
    await fillPlaceholder(surface, /이름을 입력해 주세요/, projectName);
    await submitCreateForm(
      page,
      surface,
      (url, method) => method === 'POST' && /\/identity\/projects(?:\?|$)/.test(url),
      '프로젝트 생성',
    );
    await openContrabassList(page, '/contrabass/management/project');
    await page.getByPlaceholder(/항목 이름|Please enter|입력/).first().fill(projectName);
    await page.keyboard.press('Enter');
    await waitForContrabassListReady(page);
    projectRow = page.locator('tbody tr').filter({
      has: page.getByText(projectName, { exact: true }),
    }).first();
    exists = await projectRow.count() > 0;
  }

  if (!exists) {
    throw new Error(`대상 프로젝트 "${projectName}"를 찾거나 만들지 못했습니다.`);
  }

  saveIdsEnv(IDS_KEYS.PROJECT_NAME, projectName);

  const openQuota = async (row: Locator) => {
    await openRowAction(page, row, /쿼터 수정|Edit Quota/);
    await page.waitForURL(url => url.pathname.includes('/quota/') && url.pathname.includes('/edit'), {
      timeout: 25_000,
    });
  };

  await openQuota(projectRow);
  await fillNumberByLabel(page, /^인스턴스\s*\*?$/, '인스턴스를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^(vCPU|가상 CPU)\s*\*?$/, 'vCPU를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^RAM\s*\*?$/, 'RAM를 입력해 주세요.', '-1');
  await fillNumberByLabel(page, /^볼륨\s*\*?$/, '볼륨을 입력해 주세요.', '-1');

  const quotaResponsePromise = page.waitForResponse(response => (
    response.request().method() === 'PUT'
    && /\/identity\/projects\/[^/]+\/quota(?:\?|$)/.test(response.url())
  ));
  await page.getByRole('button', { name: /수정|Edit/ }).click();
  await assertContrabassResponse(await quotaResponsePromise, '프로젝트 쿼터 수정');
  await page.waitForURL(url => url.pathname === '/contrabass/management/project', {
    timeout: 25_000,
  });

  await page.getByPlaceholder(/항목 이름|Please enter/).first().fill(projectName);
  await page.keyboard.press('Enter');
  await waitForContrabassListReady(page);
  const verifyRow = page.locator('tbody tr').filter({
    has: page.getByText(projectName, { exact: true }),
  }).first();
  await openQuota(verifyRow);
  await expect(await numberInputByLabel(page, /^인스턴스\s*\*?$/, '인스턴스를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^(vCPU|가상 CPU)\s*\*?$/, 'vCPU를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^RAM\s*\*?$/, 'RAM를 입력해 주세요.')).toHaveValue('-1');
  await expect(await numberInputByLabel(page, /^볼륨\s*\*?$/, '볼륨을 입력해 주세요.')).toHaveValue('-1');
  await captureStep(page, testInfo, 'INT_CON_001-success');
  await switchProject(page, projectName);
}
