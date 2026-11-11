import { expect, type Locator, type Page, type Response } from '@playwright/test';
import {
  clickCreateSubmitInSurface, clickListCreate, pageCreateSurface, ResourceForm,
  selectDropdownOption, submitCreateForm, waitForCreateSurface,
} from '../ui/form';
import { CONTRABASS_MENU, openContrabassList, openContrabassMenuList } from '../ui/menu';
import { resource } from '../../../common/logging/contrabass-run-log';
import { dismissVisibleCloudViewPanel } from '../ui/screen';
import { findTableRow, openRowAction, selectTableRow, setTableRowChecked } from '../ui/table';
import { IDS_KEYS, requireIdsEnv, requireImageName, saveIdsEnv, TEST_ENV } from './env';
import { waitForInstancesReadyByApi } from './instance-status-api';

export const DEFAULT_INSTANCE_BOOT_VOLUME_SIZE_GIB = '12';

const CREATE_STEP_TIMEOUT_MS = 60_000;
export const INSTANCE_IMAGE_COLUMN = /^이미지(?:명|\s|$)|^Image(?:\s|$)|디스크 포맷|공유 범위/i;
export const INSTANCE_FLAVOR_COLUMN = /^인스턴스 유형(?:\s|$)|^Flavor(?:\s|$)|가상 CPU|가상 메모리/i;

export async function openInstanceCreateForm(page: Page, expectedProject?: string): Promise<Locator> {
  await openContrabassMenuList(page, CONTRABASS_MENU.instance, expectedProject);
  await clickListCreate(page);
  return waitForCreateSurface(page, /인스턴스 생성|Create Instance/i);
}

export async function submitInstanceCreation(page: Page, label: string): Promise<Response> {
  return submitCreateForm(
    page,
    pageCreateSurface(page),
    (url, method) => method === 'POST' && /\/compute\/servers(?:\?|$)/.test(url),
    label,
  );
}

export async function fillBootVolumeSize(input: Locator, sizeGiB: string): Promise<void> {
  await expect(input).toBeVisible({ timeout: 15_000 });
  await input.fill(sizeGiB);
  await input.press('Tab');
  await expect(input).toHaveValue(sizeGiB);
}

export function instanceNetworkAddButton(page: Page): Locator {
  return page.getByRole('button', { name: /고정 IP 추가|Add Fixed IP/i })
    .or(page.getByText(/^\+?\s*고정 IP 추가$/)).filter({ visible: true }).first();
}

export async function openInstanceNetworkPicker(page: Page): Promise<void> {
  const button = instanceNetworkAddButton(page);
  await expect(button).toBeEnabled({ timeout: CREATE_STEP_TIMEOUT_MS });
  await button.click();
}

export async function selectInstanceSegment(root: Locator, networkName: string): Promise<void> {
  const search = root.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await new ResourceForm(root.page()).searchAndSelectRow(root, search, networkName, 'VPC 세그먼트');
}

class InstanceCreateForm extends ResourceForm {
  private readonly nextButton = this.page
    .getByRole('button', { name: /다음|Next/i, exact: true }).filter({ visible: true }).last();

  async goToNextStep(destination?: Locator): Promise<void> {
    const formErrors = this.surface.locator('.ant-form-item-has-error').filter({ visible: true });
    const maxAttempts = destination ? 2 : 1;
    for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
      if (destination && await destination.isVisible()) return;
      await this.waitForFormReady();
      await expect(formErrors, '다음 단계 이동 전 필수 입력 오류 확인').toHaveCount(0);
      await expect(this.nextButton).toBeEnabled({ timeout: CREATE_STEP_TIMEOUT_MS });
      await this.nextButton.click();
      await this.waitForFormReady();
      if (!destination) return;
      try {
        await destination.waitFor({ state: 'visible', timeout: 10_000 });
        return;
      } catch (error) {
        if (attempt === maxAttempts || this.page.isClosed()) throw error;
        console.warn('[인스턴스 생성] 다음 단계가 표시되지 않아 입력 상태 확인 후 다시 이동합니다.');
      }
    }
  }

  async selectInstanceImage(imageName: string): Promise<void> {
    const imageTable = this.resourceTable(INSTANCE_IMAGE_COLUMN);
    const search = imageTable.getByRole('textbox', {
      name: /항목 이름 또는 값을 입력해 주세요\.?|Please enter/i,
    }).first();
    await expect(imageTable, '인스턴스 생성 이미지 표가 표시되어야 합니다.')
      .toBeVisible({ timeout: CREATE_STEP_TIMEOUT_MS });
    const selectedImageRow = await this.searchAndSelectRow(
      imageTable,
      search,
      imageName,
      '이미지',
    );
    await expect(selectedImageRow).toContainText(/ACTIVE|활성/i);
  }

  async selectInstanceFlavor(flavorName: string): Promise<void> {
    const flavorTable = this.resourceTable(INSTANCE_FLAVOR_COLUMN);
    await expect(flavorTable, '인스턴스 유형 표가 표시되어야 합니다.')
      .toBeVisible({ timeout: CREATE_STEP_TIMEOUT_MS });
    const search = flavorTable.getByRole('textbox', {
      name: /항목 이름 또는 값을 입력해 주세요\.?|Please enter/i,
    }).first();
    await this.searchAndSelectRow(
      flavorTable,
      search,
      flavorName,
      '인스턴스 유형',
    );
  }
}

async function selectInstanceNamedRow(root: Page | Locator, name: string): Promise<void> {
  await selectTableRow(root.locator('tbody tr').filter({ hasText: name }).first());
}

async function clickVisibleDropdownOption(
  dropdown: Locator,
  selector: Locator,
  option: string | RegExp,
): Promise<boolean> {
  const roleOption = dropdown.getByRole('option', { name: option }).first();
  if (await roleOption.isVisible().catch(() => false)) {
    await roleOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }

  const fallbackOption = dropdown
    .locator('.ant-select-item-option')
    .filter({ hasText: option })
    .first();
  if (await fallbackOption.isVisible().catch(() => false)) {
    await fallbackOption.click();
    await expect(selector.locator('.ant-select-selection-item').first()).toHaveText(option);
    return true;
  }
  return false;
}

/** 볼륨 타입 목록은 연 뒤 맨 위에서 한 줄씩 내려가며 찾는다. */
async function scanDropdownOption(
  selector: Locator,
  option: string | RegExp,
): Promise<void> {
  await expect(selector).toBeVisible({ timeout: 15_000 });
  await selector.click();
  const page = selector.page();
  const dropdown = page.locator('.ant-select-dropdown:visible').last();
  await expect(dropdown).toBeVisible({ timeout: 10_000 });
  const holder = dropdown.locator('.rc-virtual-list-holder').first();

  if (await holder.isVisible().catch(() => false)) {
    await holder.evaluate((element: HTMLElement) => {
      element.scrollTop = 0;
      element.dispatchEvent(new Event('scroll'));
    });
    await page.waitForTimeout(400);
  }

  for (let attempt = 0; attempt < 80; attempt += 1) {
    if (await clickVisibleDropdownOption(dropdown, selector, option)) return;

    if (!(await holder.isVisible().catch(() => false))) {
      await page.keyboard.press('ArrowDown');
      await page.waitForTimeout(280);
      continue;
    }

    const reachedEnd = await holder.evaluate((element: HTMLElement) => {
      const maxScroll = Math.max(element.scrollHeight - element.clientHeight, 0);
      if (element.scrollTop >= maxScroll) return true;
      element.scrollTop = Math.min(element.scrollTop + 28, maxScroll);
      element.dispatchEvent(new Event('scroll'));
      return false;
    });
    await page.waitForTimeout(280);
    if (reachedEnd) break;
  }

  throw new Error(`드롭다운 옵션을 찾지 못했습니다: ${String(option)}`);
}

export async function selectInstanceVolumeType(
  page: Page,
  volumeTypeName: string,
  volumeType = instanceFormItem(page, /볼륨 타입|볼륨 유형/),
): Promise<void> {
  await expect(volumeType).toBeVisible({ timeout: 15_000 });
  const optionPattern = volumeTypeName === 'default'
    ? /^\s*(?:\*{0,2}default\*{0,2}|__DEFAULT__)\s*$/i
    : new RegExp(
      `^\\s*${volumeTypeName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`,
      'i',
    );
  const volumeTypeSelect = volumeType.locator('.ant-select').first();
  if (await volumeTypeSelect.isVisible().catch(() => false)) {
    await scanDropdownOption(volumeTypeSelect, optionPattern);
    return;
  }

  // 3.0.5 호환: 이전 화면은 볼륨 타입을 검색 가능한 테이블로 제공한다.
  const search = volumeType.getByPlaceholder(/항목 이름|Please enter|입력/).first();
  await expect(search).toBeVisible({ timeout: 15_000 });
  await search.fill(volumeTypeName);
  await search.press('Enter');
  const typeRow = volumeType.locator('tbody tr').filter({ hasText: optionPattern }).first();
  await expect(typeRow).toBeVisible({ timeout: 20_000 });
  await selectTableRow(typeRow);
}

export type InstanceBootSource =
  | { kind: 'image' | 'instanceSnapshot'; name: string; sizeGiB: string; volumeTypeName?: string; deleteWithInstance?: boolean }
  | { kind: 'bootableVolume' | 'volumeSnapshot'; name: string };

type InstanceNetwork =
  | { mode: 'automatic'; subnetName?: string }
  | { mode: 'fixedIp'; subnetName: string; address: string }
  | { mode: 'port'; subnetName: string; portName: string };

export type InstanceCreateOptions = {
  name: string;
  description?: string;
  source: InstanceBootSource;
  flavorName: string;
  networkName: string;
  network?: InstanceNetwork;
  expectedProject?: string;
  projectName?: string;
  securityGroupName?: string;
  replaceDefaultSecurityGroup?: boolean;
  configDrive?: boolean;
  autoPartition?: boolean;
  enableSnapshotSchedule?: boolean;
  enableNonstop?: boolean;
  toggleKeypairName?: string;
  verifySecurityGuide?: boolean;
  placementGroupName?: string;
  hostName?: string;
  availabilityZone?: string;
};

/** VOLUME_TYPE_NAME → preconditions 볼륨 타입 순으로 쓴다. */
export function selectedInstanceVolumeTypeName(): string {
  const configuredName = TEST_ENV.volumeTypeName;
  if (!configuredName) return requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  return configuredName
    .replaceAll('*', '')
    .replaceAll('_', '')
    .trim()
    .toLowerCase() === 'default'
    ? 'default'
    : configuredName;
}

/** 환경변수 기준 볼륨 타입으로 12 GiB 부팅 볼륨을 만들고 인스턴스와 함께 삭제한다. */
export function presetBootSource(
  kind: 'image' | 'instanceSnapshot' = 'image',
  name = requireImageName(),
): InstanceBootSource {
  return {
    kind,
    name,
    sizeGiB: DEFAULT_INSTANCE_BOOT_VOLUME_SIZE_GIB,
    volumeTypeName: selectedInstanceVolumeTypeName(),
    deleteWithInstance: true,
  };
}

/**
 * 모든 서비스가 인스턴스를 만들 때 쓰는 기본값. 시나리오는 다른 값만 뒤에 덮어쓴다.
 * 세그먼트는 DHCP 자동 할당이 기본이며, STATIC·포트 지정은 호출부가 networkName·network를 넘긴다.
 */
export function presetInstanceOptions(securityGroupName?: string) {
  return {
    source: presetBootSource(),
    projectName: TEST_ENV.projectName,
    flavorName: requireIdsEnv(IDS_KEYS.FLAVOR_NAME),
    networkName: requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME),
    securityGroupName: securityGroupName ?? requireIdsEnv(IDS_KEYS.SG_NAME),
    replaceDefaultSecurityGroup: true,
    configDrive: true,
    autoPartition: true,
  } satisfies Partial<InstanceCreateOptions>;
}

function instanceFormItem(root: Page | Locator, label: string | RegExp): Locator {
  return root
    .locator('.form-item > .item-label')
    .filter({ hasText: label })
    .first()
    .locator('..');
}

function instanceNumberInputByLabel(
  root: Page | Locator,
  label: string | RegExp,
): Locator {
  const formItem = instanceFormItem(root, label);
  return formItem
    .getByRole('spinbutton')
    .or(formItem.locator('.ant-input-number-input'))
    .first();
}

async function setInstanceToggle(page: Page, label: RegExp, enabled: boolean): Promise<void> {
  const checkbox = page.getByRole('checkbox', { name: label }).first();
  if (await checkbox.isVisible()) {
    await checkbox.setChecked(enabled);
    await expect(checkbox).toBeChecked({ checked: enabled });
    return;
  }

  const toggle = page.getByRole('switch', { name: label }).first().or(
    page.getByText(label).first().locator('xpath=ancestor::*[.//*[@role="switch"]][1]').getByRole('switch').first(),
  ).first();
  await expect(toggle).toBeVisible({ timeout: 15_000 });
  const expected = String(enabled);
  if (await toggle.getAttribute('aria-checked') !== expected) await toggle.click();
  await expect(toggle).toHaveAttribute('aria-checked', expected);
}

async function setInstanceSwitchByText(
  page: Page,
  label: string | RegExp,
  enabled: boolean,
): Promise<void> {
  const direct = page.getByRole('switch', { name: label }).first();
  const control = await direct.isVisible().catch(() => false)
    ? direct
    : instanceFormItem(page, label).getByRole('switch').first();
  await expect(control).toBeVisible({ timeout: 15_000 });
  const current = await control.getAttribute('aria-checked') === 'true';
  if (current !== enabled) await control.click();
}

async function configureBootSource(
  page: Page,
  form: InstanceCreateForm,
  source: InstanceBootSource,
): Promise<void> {
  if (source.kind === 'image') {
    const image = page.getByRole('radio', { name: /^이미지$|^Image$/i }).first();
    if (await image.isVisible()) {
      await image.check();
      await expect(image).toBeChecked();
    }
    await form.selectInstanceImage(source.name);
  } else if (source.kind === 'bootableVolume') {
    const radio = page.getByRole('radio', { name: /^(부팅 가능한 볼륨|Bootable Volume)$/i });
    await radio.check();
    await expect(radio).toBeChecked();
    const root = pageCreateSurface(page);
    const row = await form.searchAndSelectRow(
      root, root.getByPlaceholder(/항목 이름|Please enter|입력/).first(), source.name, '부팅 가능한 볼륨',
    );
    await expect(row).toContainText(/AVAILABLE|사용\s*가능/i);
  } else {
    const label = source.kind === 'instanceSnapshot' ? /인스턴스 스냅샷/ : /볼륨 스냅샷|Volume Snapshot/i;
    const radio = page.getByRole('radio', { name: label }).first();
    if (source.kind === 'volumeSnapshot' || await radio.isVisible()) await expect(radio).toBeChecked();
    await expect(page.getByText(source.name, { exact: false }).first()).toBeVisible({ timeout: 15_000 });
    if (source.kind === 'instanceSnapshot') await setInstanceSwitchByText(page, /볼륨 생성/, true);
  }

  if ('sizeGiB' in source) {
    const input = page.getByRole('spinbutton', { name: /볼륨을 입력해 주세요/ }).first()
      .or(instanceNumberInputByLabel(page, /볼륨 크기/)).first();
    await fillBootVolumeSize(input, source.sizeGiB);
    if (source.deleteWithInstance !== undefined) {
      await setInstanceToggle(page, /인스턴스와 일괄 삭제|Delete.*instance/i, source.deleteWithInstance);
    }
    if (source.volumeTypeName) await selectInstanceVolumeType(page, source.volumeTypeName);
  }
}

async function configureNonstop(page: Page, source: InstanceBootSource, enabled: boolean): Promise<void> {
  await setInstanceSwitchByText(page, /무중단 인스턴스 유형 변경 허용/, enabled);
  if (enabled && source.kind === 'image') {
    for (const label of [/최대 가상 CPU/, /최대 가상 메모리/]) {
      const input = instanceNumberInputByLabel(page, label);
      await expect(input).toBeVisible({ timeout: 10_000 });
      await input.fill('16');
      await input.press('Tab');
      await expect(input).toHaveValue('16');
    }
  }
}

async function dismissSegmentModalHints(modal: Locator): Promise<void> {
  for (const closeButton of await modal.getByRole('button', { name: 'close' }).all()) {
    if (await closeButton.isVisible().catch(() => false)) {
      await closeButton.click().catch(() => undefined);
    }
  }
}

async function configureInstanceNetwork(page: Page, form: InstanceCreateForm, options: InstanceCreateOptions): Promise<void> {
  const network = options.network ?? { mode: 'automatic' };
  // 할당 방식 라디오는 첫 단계에만 있으므로, 창 판별 뒤에는 단계와 무관한 표시 중인 창을 쓴다.
  const allocationDialog = page.locator('.ant-modal, .ant-drawer, [role="dialog"]')
    .filter({ visible: true })
    .filter({ has: page.getByRole('radio', { name: /세그먼트 내 자동 할당|서브넷 내 수동 할당|포트 지정/ }) })
    .last();
  const dialog = page.locator('.ant-modal, .ant-drawer').filter({ visible: true }).last();
  const row = page.getByRole('row').filter({ has: page.getByText(options.networkName, { exact: true }) }).first();

  for (let attempt = 1; ; attempt += 1) {
    try {
      await dismissVisibleCloudViewPanel(page).catch(() => undefined);
      await openInstanceNetworkPicker(page);
      const allocationLabel = {
        automatic: /세그먼트 내 자동 할당/,
        fixedIp: /서브넷 내 수동 할당/,
        port: /포트 지정/,
      }[network.mode];
      const allocation = page.getByRole('radio', { name: allocationLabel }).filter({ visible: true }).first();
      await expect(allocation).toBeVisible({ timeout: 15_000 });
      const floating = await allocationDialog.isVisible();
      const root = floating ? dialog : pageCreateSurface(page);
      if (floating) await dismissSegmentModalHints(dialog);
      await allocation.check();
      await expect(allocation).toBeChecked();
      await selectInstanceSegment(root, options.networkName);

      const next = root.getByRole('button', { name: /^(다음|Next)$/i }).filter({ visible: true }).last();
      const search = root.getByPlaceholder(/항목 이름|Please enter|입력/).first();
      if (network.mode === 'automatic') {
        if (network.subnetName) {
          // 자동 할당에서 서브넷 행을 제공하는 화면에서만 기존 선택을 적용한다.
          const subnet = root.getByRole('row')
            .filter({ has: page.getByText(network.subnetName, { exact: true }) }).first();
          if (await subnet.isVisible()) await selectTableRow(subnet);
        }
      } else {
        await next.click();
        await form.searchAndSelectRow(root, search, network.subnetName, '서브넷');
        await next.click();
        if (network.mode === 'port') {
          await form.searchAndSelectRow(root, search, network.portName, '포트');
        } else {
          const ip = root.getByLabel(/IP|주소/).first()
            .or(root.getByPlaceholder(/IP|주소/).first());
          await ip.fill(network.address);
        }
      }

      const add = root.getByRole('button', { name: /^(추가|Add)$/i }).last();
      await expect(add).toBeEnabled();
      await add.click();
      if (floating) await expect(dialog).toBeHidden({ timeout: 45_000 });
      await form.waitForFormReady();
      return;
    } catch (error) {
      if (page.isClosed()) throw error;
      if (!await dialog.isVisible() && await row.isVisible()) return;
      if (attempt >= 3) throw error;
      if (await dialog.isVisible()) {
        await dialog.getByRole('button', { name: /^(취소|Cancel)$/i }).last().click();
        await expect(dialog).toBeHidden({ timeout: 10_000 });
      }
      console.warn(`[인스턴스 생성] 세그먼트 설정을 다시 엽니다 (${attempt + 1}/3).`);
    }
  }
}

async function configureInstanceSecurity(
  page: Page,
  options: InstanceCreateOptions,
): Promise<void> {
  if (options.securityGroupName) {
    const securityGroupName = options.securityGroupName;
    const useDefaultOnly = /^default$/i.test(securityGroupName);
    const securityGroup = instanceFormItem(page, /보안 그룹/);
    const defaultRow = securityGroup.locator('tbody tr').filter({ hasText: /^default/i }).first();
    if (options.replaceDefaultSecurityGroup && !useDefaultOnly && await defaultRow.isVisible()) {
      await setTableRowChecked(defaultRow, false);
    }

    const search = securityGroup.getByPlaceholder(/항목 이름|Please enter|입력/).first();
    await expect(search).toBeVisible({ timeout: 15_000 });
    await search.fill(securityGroupName);
    await search.press('Enter');
    await setTableRowChecked(
      useDefaultOnly
        ? defaultRow
        : securityGroup.getByRole('row').filter({ has: page.getByText(securityGroupName, { exact: true }) }).first(),
      true,
    );
  }

  if (options.verifySecurityGuide) {
    await expect(page.getByText(
      /인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
    ).first()).toBeVisible();
  }

  if (options.toggleKeypairName) {
    const keypair = instanceFormItem(page, /키\s*페어|Key\s*Pair/i);
    await expect(keypair).toBeVisible({ timeout: 15_000 });
    const keypairSearch = keypair
      .getByPlaceholder(/항목 이름|Please enter|입력/)
      .first();
    await expect(keypairSearch).toBeVisible({ timeout: 15_000 });
    await keypairSearch.fill(options.toggleKeypairName);
    await keypairSearch.press('Enter');
    const keypairRow = keypair.locator('tbody tr')
      .filter({ hasText: options.toggleKeypairName })
      .first();
    await setTableRowChecked(keypairRow, true);
    await setTableRowChecked(keypairRow, false);
  }
}

async function configureInstanceSnapshotSchedule(page: Page): Promise<void> {
  await setInstanceSwitchByText(page, /스냅샷 자동 생성|백업 스케줄/, true);
  const target = new Date(Date.now() + 10 * 60_000);
  const timeItem = instanceFormItem(page, /시간 선택/);
  const selectors = timeItem.locator('.ant-select');
  await expect(selectors).toHaveCount(2);
  await selectDropdownOption(selectors.nth(0), new RegExp(`^0?${target.getHours()}$`));
  await selectDropdownOption(
    selectors.nth(1),
    new RegExp(`^${String(target.getMinutes()).padStart(2, '0')}$`),
  );
  await selectDropdownOption(
    instanceFormItem(page, /스냅샷 생성 횟수/).locator('.ant-select').first(),
    /^7(?:\s*회)?$/,
  );
}

async function fillInstanceCreationForm(
  page: Page,
  options: InstanceCreateOptions,
): Promise<void> {
  const { source } = options;
  const form = new InstanceCreateForm(page);
  let createSurface: Locator;
  if (source.kind === 'instanceSnapshot' || source.kind === 'volumeSnapshot') {
    if (source.kind === 'instanceSnapshot') {
      await openContrabassMenuList(page, CONTRABASS_MENU.instanceSnapshot);
    } else {
      await openContrabassList(page, CONTRABASS_MENU.volumeSnapshot.pathPrefix);
    }
    const snapshot = await findTableRow(page, source.name);
    if (source.kind === 'volumeSnapshot') await expect(snapshot).toContainText(/AVAILABLE|사용\s*가능/i);
    await openRowAction(page, snapshot, /인스턴스 생성|Create Instance/i);
    createSurface = await waitForCreateSurface(page, /인스턴스 생성|Create Instance/i);
  } else {
    createSurface = await openInstanceCreateForm(page, options.expectedProject);
  }

  const name = createSurface.getByPlaceholder(/이름을 입력해 주세요/).first();
  await expect(name).toBeVisible({ timeout: 15_000 });
  await name.fill(options.name);

  await expect(name).toHaveValue(options.name);
  if (options.description !== undefined) {
    const description = createSurface.getByPlaceholder(/설명/).first();
    await description.fill(options.description);
    await expect(description).toHaveValue(options.description);
  }
  if (options.projectName && source.kind !== 'instanceSnapshot' && source.kind !== 'volumeSnapshot') {
    await selectInstanceNamedRow(page, options.projectName);
  }
  if (options.placementGroupName) {
    const placement = page.getByRole('radio', { name: /배치 그룹/ }).first();
    await expect(placement).toBeVisible({ timeout: 15_000 });
    await placement.check();
    await expect(placement).toBeChecked();
    await selectInstanceNamedRow(page, options.placementGroupName);
  } else if (options.hostName) {
    const host = page.getByRole('radio', { name: /호스트 지정/ }).first();
    await expect(host).toBeVisible({ timeout: 15_000 });
    await host.check();
    await expect(host).toBeChecked();
    if (options.hostName) {
      // 호스트 선택 상자는 가용성 존을 고른 뒤에야 [가용성 존, 호스트] 두 번째로 나타난다.
      const hostItem = instanceFormItem(page, /^호스트 지정$/);
      const exact = (value: string) => new RegExp(`^${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`);
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostItem.locator('.ant-select').first(), exact(options.availabilityZone ?? 'nova'));
      const hostSelect = hostItem.locator('.ant-select').nth(1);
      await expect(hostSelect).toBeVisible({ timeout: 15_000 });
      await expect(hostItem.locator('.ant-spin-blur')).toHaveCount(0, { timeout: 30_000 });
      await selectDropdownOption(hostSelect, exact(options.hostName));
    }
  }
  await form.goToNextStep();
  await configureBootSource(page, form, source);
  await form.selectInstanceFlavor(options.flavorName);
  if (options.enableNonstop !== undefined) await configureNonstop(page, source, options.enableNonstop);
  await form.goToNextStep(instanceNetworkAddButton(page));
  await configureInstanceNetwork(page, form, options);
  await form.goToNextStep();
  await configureInstanceSecurity(page, options);
  await form.goToNextStep();
  if (options.autoPartition) {
    const autoPartition = instanceFormItem(page, /디스크 파티셔닝/)
      .getByRole('radio', { name: /자동/ }).first();
    if (await autoPartition.isVisible()) {
      await autoPartition.check();
      await expect(autoPartition).toBeChecked();
    }
  }
  if (options.configDrive !== undefined) {
    await setInstanceToggle(page, /설정 드라이브|설정 디스크|Config Drive/i, options.configDrive);
  }
  if (options.enableSnapshotSchedule) await configureInstanceSnapshotSchedule(page);
}

export async function createInstance(page: Page, options: InstanceCreateOptions): Promise<void> {
  await fillInstanceCreationForm(page, options);
  await submitInstanceCreation(page, `인스턴스 ${options.name} 생성`);
}

export async function expectInstanceCreationRejected(page: Page, options: InstanceCreateOptions): Promise<void> {
  await fillInstanceCreationForm(page, options);
  await clickCreateSubmitInSurface(pageCreateSurface(page));
  await expect(page.getByText(
    /실패|오류|호스트가 없|배치 정책|anti-?a[f]*inity|생성할 수 없|쿼터|quota/i,
  ).first()).toBeVisible({ timeout: 45_000 });
}

/** 제출에 성공한 VM을 완료 대기 전에 삭제 대상에 기록한다. */
export function recordCreatedInstance(key: string, name: string, storedNames = name): void {
  saveIdsEnv(key, storedNames);
  resource('CREATED', 'instance', name);
}

/** 인스턴스를 만들고 삭제 대상에 기록한 뒤 ACTIVE까지 기다린다. 실행 로그 단계는 호출하는 시나리오가 남긴다. */
export async function createReadyInstance(
  page: Page,
  idsKey: string,
  options: InstanceCreateOptions,
): Promise<void> {
  await createInstance(page, options);
  recordCreatedInstance(idsKey, options.name);
  await waitForInstancesReadyByApi(page, [options.name], options.projectName ?? TEST_ENV.projectName);
}
