import {
  expect,
  type Page,
  type TestInfo,
} from '@playwright/test';

import {
  captureStep,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
} from '../../support/env';
import {
  clickListCreate,
  fillPlaceholder,
  findTableRow,
  openRowAction,
  pageCreateSurface,
  selectByLabel,
  submitCreateForm,
  switchProject,
  waitForContrabassListReady,
  waitForContrabassReady,
  waitForCreateSurface,
} from '../../utils';

export async function createSecurityGroupWithIngress(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const targetProject = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const targetSgName = generateResourceName('sg');
  await switchProject(page, targetProject);
  await openMenuGroup(page, 'VPC');
  await clickMenuItem(page, '보안 그룹');
  await waitForContrabassReady(page, targetProject);
  await waitForContrabassListReady(page);
  await clickListCreate(page);
  const form = await waitForCreateSurface(page, /보안 그룹 생성|Create Security Group/);
  await fillPlaceholder(form, /이름을 입력해 주세요/, targetSgName);
  await form.getByPlaceholder(/설명을 입력해 주세요/).fill('BQA Test Security Group');
  await captureStep(page, testInfo, 'security_group_filled_form');
  await submitCreateForm(
    page,
    form,
    (url, method) => method === 'POST' && /\/network\/security-groups(?:\?|$)/.test(url),
    `보안 그룹 ${targetSgName} 생성`,
  );
  saveIdsEnv(IDS_KEYS.SG_NAME, targetSgName);

  const row = await findTableRow(page, targetSgName);
  await openRowAction(page, row, /보안 규칙 관리/);
  await page.waitForURL(url => url.pathname.includes('/rule-create'), { timeout: 15_000 });

  await selectByLabel(page, /프로토콜|Protocol/, /^Any$/i);
  await selectByLabel(page, /경로|Direction/, /^Ingress$/i);
  const allPorts = page.getByRole('radio', { name: /모든 포트|All Ports/ })
    .or(page.locator('.ant-radio-wrapper').filter({ hasText: /모든 포트|All Ports/ }));
  await allPorts.first().click();
  const cidr = page.getByRole('radio', { name: /^CIDR/i })
    .or(page.locator('.ant-radio-wrapper').filter({ hasText: /^CIDR/i }));
  await cidr.first().click();
  const ipInput = page.getByPlaceholder(/원격|CIDR|IP/).last();
  await expect(ipInput).toBeVisible({ timeout: 10_000 });
  await ipInput.fill('0.0.0.0/0');
  await captureStep(page, testInfo, 'security_group_rule_filled');
  await submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/network\/security-group-rules(?:\?|$)/.test(url),
    `보안 그룹 ${targetSgName} 규칙 생성`,
  );
  await page.waitForURL(url => (
    url.pathname.startsWith('/contrabass/network/security-group/')
    && !url.pathname.includes('/rule-create')
  ), { timeout: 25_000 });
  const ruleRow = page.locator('tr')
    .filter({ hasText: /Ingress|수신/i })
    .filter({ hasText: '0.0.0.0/0' })
    .first();
  await expect(ruleRow).toBeVisible();
  await captureStep(page, testInfo, 'INT_CON_013-success');
}
