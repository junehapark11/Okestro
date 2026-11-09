import {
  expect,
  type Locator,
  type Page,
  type Response,
} from '@playwright/test';

import {
  assertContrabassResponse,
  ContrabassResponseError,
  waitForContrabassListReady,
  waitForContrabassReady,
  isSuccessfulReturnCode,
} from '../ui/screen';
import { openContrabassList } from '../ui/menu';
import { findTableRow, openRowAction, waitForTableStatus } from '../ui/table';
import { clickListCreate, pageCreateSurface, submitCreateForm } from '../ui/form';
import { extendContrabassSessionIfPrompted } from './auth';
import { captureImageApiHeaders, refreshAndFindActiveImage, waitForImageApiActive } from './image';
import { waitForClickedDelete } from './delete';
import { assertValidCinderResourceName } from './cinder-data';
import { selectNovaNamedRow, selectNovaVolumeType } from './nova-instance';

export const CINDER_PATHS = {
  image: '/contrabass/initialization/image',
  instance: '/contrabass/compute/instance',
  snapshot: '/contrabass/storage/volume-snapshot',
  snapshotCreate: '/contrabass/storage/volume/snapshot/create',
  volume: '/contrabass/storage/volume',
  volumeCreate: '/contrabass/storage/volume/create',
  volumeGroup: '/contrabass/storage/volume-group',
  volumeType: '/contrabass/storage/volume-type',
} as const;

export type CinderInstanceData = {
  name: string;
  imageName: string;
  flavorName: string;
  networkName: string;
  bootVolumeSizeGiB: string;
  /** 1단계 프로젝트 표에서 고를 소유 프로젝트. 없으면 화면 기본값을 둔다. */
  projectName?: string;
  /** 부팅 볼륨 타입. 없으면 화면 기본값을 둔다. */
  volumeTypeName?: string;
};

export type CinderVolumeData = {
  name: string;
  sizeGiB: string;
  imageName?: string;
  volumeTypeName?: string;
  availabilityZone?: string;
  /** 이름과 용량만 입력한다. 프로젝트·가용성 존·볼륨 소스·볼륨 타입은 건드리지 않는다. */
  nameAndSizeOnly?: boolean;
};

export type AttachedVolume = {
  name: string;
  sizeGiB: string;
};

const RESOURCE_STATUS_TIMEOUT_MS = 10 * 60_000;
const CREATE_STEP_TIMEOUT_MS = 60_000;
const QOS_METADATA_ATTEMPTS = 3;
const QOS_DIALOG_ACTION_TIMEOUT_MS = 10_000;
const SERVER_LIST_API = '/v1/contrabass/admin/compute/servers';
const VOLUME_LIST_API = '/v1/contrabass/admin/block-storage/volumes';
const VOLUME_GROUP_LIST_API = '/v1/contrabass/admin/block-storage/volume-groups';
const SNAPSHOT_LIST_API = '/v1/contrabass/admin/block-storage/volumes/snapshots';
const LIST_API_HEADER_NAMES = [
  'accept',
  'accept-language',
  'authorization',
  'x-project-id',
  'x-project-name',
  'x-provider-id',
  'x-provider-name',
] as const;
const confirmedPrerequisiteImages = new Set<string>();

export class CinderPage {
  private readonly page: Page;
  private readonly listCreateButton: Locator;
  private readonly itemSearchInputs: Locator;
  private readonly resourceNameInput: Locator;
  private readonly nextButton: Locator;
  private readonly addFixedIpButton: Locator;
  private readonly instanceSubmitButton: Locator;
  private readonly surface: Locator;
  private readonly volumeSizeInput: Locator;
  private readonly volumeExtensionSizeInput: Locator;
  private readonly confirmButton: Locator;
  private readonly bootableVolumeSource: Locator;
  private readonly configDriveCheckbox: Locator;
  private readonly configDriveSwitch: Locator;
  private readonly snapshotCreateHeading: Locator;
  private readonly loadingControls: Locator;
  private readonly formErrors: Locator;
  private readonly sessionDialog: Locator;

  constructor(page: Page) {
    this.page = page;
    this.surface = pageCreateSurface(page);
    this.loadingControls = this.surface.locator('.ant-spin-spinning, .ant-spin-blur, .ant-select-loading').filter({ visible: true });
    this.formErrors = this.surface.locator('.ant-form-item-has-error').filter({ visible: true });
    this.sessionDialog = page.getByRole('dialog').filter({ visible: true })
      .filter({ hasText: /로그인 시간이 만료|계속 작업하시려면/ }).last();
    this.snapshotCreateHeading = page.getByRole('heading', {
      name: /^(?:볼륨 스냅샷 생성|Create Volume Snapshot)$/i,
    });
    this.volumeSizeInput = this.surface.getByRole('spinbutton', { name: /용량을 입력해 주세요\.?/ }).first();
    this.volumeExtensionSizeInput = page.getByRole('spinbutton', { name: '사양을 입력해 주세요' })
      .filter({ visible: true }).last();
    this.confirmButton = page.getByRole('button', { name: /확인|Confirm|OK/i, exact: true })
      .filter({ visible: true }).last();
    this.bootableVolumeSource = page.getByRole('radio', { name: '부팅 가능한 볼륨', exact: true });
    this.configDriveCheckbox = page.getByRole('checkbox', { name: '설정 디스크를 붙여서 인스턴스 부팅' });
    this.configDriveSwitch = page.getByText('설정 드라이브', { exact: true })
      .locator('xpath=ancestor::*[.//*[@role="switch"]][1]').getByRole('switch');
    this.listCreateButton = page
      .getByRole('button', { name: /^(?:add\s*)?생성$|^\+\s*생성$|^Create$/i })
      .filter({ visible: true });
    this.itemSearchInputs = page.getByRole('textbox', {
      name: /항목 이름 또는 값을 입력해 주세요\.?|Please enter/i,
    });
    this.resourceNameInput = page
      .getByRole('textbox', { name: /이름을 입력해 주세요\.?/ })
      .first();
    this.nextButton = page
      .getByRole('button', { name: /다음|Next/i, exact: true })
      .filter({ visible: true })
      .last();
    this.addFixedIpButton = page.getByRole('button', {
      name: /고정 IP 추가|Add Fixed IP/i,
    });
    this.instanceSubmitButton = page
      .getByRole('button', { name: /생성|Create/i, exact: true })
      .filter({ visible: true })
      .last();
  }

  async expectPrerequisiteImageAvailable(projectName: string, imageName: string): Promise<void> {
    const key = `${projectName}\0${imageName}`;
    if (confirmedPrerequisiteImages.has(key)) return;
    const [response] = await Promise.all([
      this.page.waitForResponse(response => response.request().method() === 'GET'
        && new URL(response.url()).pathname === '/v1/contrabass/admin/compute/images'),
      openContrabassList(this.page, CINDER_PATHS.volumeCreate, projectName),
    ]);
    const payload = await assertContrabassResponse(response, 'Cinder 사전조건 이미지 목록 조회');
    if (!Array.isArray(payload.data)) {
      throw new Error('[Cinder 사전조건] 이미지 목록 응답에 data 배열이 없습니다.');
    }
    const matches = payload.data.filter(image => image?.name === imageName);
    if (matches.length !== 1) {
      const incomplete = Number(payload.totalCount) > payload.data.length;
      throw new Error(
        `[Cinder 사전조건] 프로젝트 "${projectName}"에서 이미지 "${imageName}"를 확인할 수 없습니다. `
        + (incomplete ? '이미지 목록이 일부만 조회되었습니다. ' : `일치하는 이미지: ${matches.length}개. `)
        + '검증 환경의 IMAGE_NAME 또는 선택된 이미지를 확인하세요. '
        + '요청한 이미지 대신 다른 이미지를 선택하지 않습니다.',
      );
    }
    await expect(matches[0].status?.toUpperCase(),
      `[Cinder 사전조건] 이미지 "${imageName}"가 ACTIVE여야 합니다. 검증 환경에서 고른 이미지를 확인하세요.`,
    ).toBe('ACTIVE');
    confirmedPrerequisiteImages.add(key);
  }

  /**
   * 목록 화면 새로고침 없이 볼륨 그룹 목록 API만 폴링한다.
   * 헤더는 목록 재진입(goto) 또는 쿠키로 받고, AVAILABLE 확인 후 호출측에서 메뉴 재진입한다.
   */
  async waitUntilVolumeGroupAvailable(name: string): Promise<void> {
    let headers = await this.captureVolumeGroupListHeaders();
    let terminalStatus = '';
    await expect.poll(async () => {
      await this.extendSessionIfPrompted();
      const fetched = await this.fetchNamedRecordsFresh(
        VOLUME_GROUP_LIST_API,
        headers,
        () => this.captureVolumeGroupListHeaders(),
      );
      headers = fetched.headers;
      const { records } = fetched;
      const record = records.find(item => item.name === name);
      if (!record) return false;
      const status = String(record.status ?? '').toLowerCase();
      if (/error|failed/.test(status)) {
        terminalStatus = status;
        return true;
      }
      return status === 'available';
    }, {
      message: `${name} AVAILABLE 상태여야 합니다.`,
      timeout: RESOURCE_STATUS_TIMEOUT_MS,
      intervals: [2_000, 5_000, 10_000],
    }).toBe(true);
    if (terminalStatus) {
      throw new Error(`${name} AVAILABLE 상태여야 합니다. 실패: ${terminalStatus}`);
    }
  }

  private async captureVolumeGroupListHeaders(): Promise<Record<string, string>> {
    const requestPromise = this.page.waitForRequest(request => {
      try {
        const pathname = new URL(request.url()).pathname;
        return request.method() === 'GET' && /\/block-storage\/volume-groups\/?$/.test(pathname);
      } catch {
        return false;
      }
    }, { timeout: 60_000 }).catch(() => undefined);
    await openContrabassList(this.page, CINDER_PATHS.volumeGroup);
    const request = await requestPromise;
    const headers: Record<string, string> = {};
    if (request) {
      const source = request.headers();
      for (const name of LIST_API_HEADER_NAMES) {
        if (source[name]) headers[name] = source[name];
      }
    }
    if (!headers.authorization) {
      const authorization = await this.authorizationFromCookie();
      if (authorization) headers.authorization = authorization;
    }
    if (!headers.authorization) {
      throw new Error(`${VOLUME_GROUP_LIST_API} 상태 확인에 필요한 인증 헤더를 확인하지 못했습니다.`);
    }
    return headers;
  }

  async expectPrerequisiteVolumeGroupAvailable(name: string): Promise<void> {
    await waitForTableStatus(
      this.page,
      CINDER_PATHS.volumeGroup,
      name,
      /AVAILABLE|사용 가능|사용가능/i,
      RESOURCE_STATUS_TIMEOUT_MS,
    );
  }

  async expectPrerequisiteVolumeType(name: string): Promise<void> {
    await this.openVolumeTypeTab();
    await expect(await findTableRow(this.page, name)).toBeVisible();
  }

  async createMultiAttachVolumeType(
    name: string,
    storageBackendName?: string,
  ): Promise<void> {
    await this.openVolumeTypeTab();
    await this.clickListCreate();
    const dialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .filter({ hasText: /볼륨 타입 생성|Create Volume Type/i })
      .last();
    await expect(dialog).toBeVisible({ timeout: 20_000 });

    const nameInput = dialog
      .getByRole('textbox', { name: /이름을 입력해 주세요\.?/ })
      .first()
      .or(dialog.getByPlaceholder(/이름/))
      .first();
    await this.fillResourceName(name, nameInput);
    const desc = dialog.getByPlaceholder(/설명/).first();
    if (await desc.isVisible().catch(() => false)) {
      await desc.fill('QA Multiattach Volume Type');
    }

    await this.enableFormToggle(dialog, /다중 연결|Multi.?Attach|multiattach/i, true);
    await this.enableFormToggle(dialog, /공개|Public/i, true);
    await this.selectStorageBackend(dialog, storageBackendName);
    await this.fillVisibleKeyValues(dialog, { multiattach: '<is> True' });

    await submitCreateForm(
      this.page,
      dialog,
      (url, method) => method === 'POST' && /\/block-storage\/volumes\/volume-type(?:\?|$)/.test(url),
      `볼륨 타입 ${name} 생성`,
    );

    await this.openVolumeTypeTab();
    const createdRow = await findTableRow(this.page, name);
    await expect(createdRow).toBeVisible();
    if (!await createdRow.getByText(/multiattach/i).isVisible().catch(() => false)) {
      await this.configureVolumeTypeMetadata(name, { multiattach: '<is> True' });
    }
  }

  async configureVolumeTypeMetadata(
    volumeTypeName: string,
    metadata: Readonly<Record<string, string>>,
  ): Promise<void> {
    await this.openVolumeTypeTab();
    const volumeTypeRow = await findTableRow(this.page, volumeTypeName);
    await openRowAction(this.page, volumeTypeRow, /메타데이터|추가 스펙|Extra Spec/i);

    const metadataDialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .filter({ has: this.page.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i) })
      .last();
    await expect(metadataDialog).toBeVisible({ timeout: 20_000 });
    await this.fillVisibleKeyValues(metadataDialog, metadata);
    await metadataDialog
      .getByRole('button', { name: /확인|Confirm|OK/i, exact: true })
      .click();
    await expect(metadataDialog).toBeHidden({ timeout: 60_000 });

    await this.openVolumeTypeTab();
    const configuredRow = await findTableRow(this.page, volumeTypeName);
    for (const [key, value] of Object.entries(metadata)) {
      await expect(configuredRow).toContainText(new RegExp(`${key}[\\s:=]+${escapeRegExp(value)}`, 'i'));
    }
  }

  async createQosSpec(qosName: string): Promise<void> {
    await this.openQosTab();
    await this.clickListCreate();

    const dialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .filter({ hasText: /QoS Specs 생성|Create QoS/i })
      .last();
    await expect(dialog).toBeVisible({ timeout: 20_000 });
    await this.fillResourceName(qosName, dialog
      .getByRole('textbox', { name: /이름을 입력해 주세요\.?/ }).first());

    const consumerItem = dialog
      .locator('.ant-form-item, .form-item')
      .filter({ hasText: /적용 대상|Consumer/i })
      .first();
    const consumerSelector = consumerItem
      .getByRole('combobox')
      .or(consumerItem.locator('.ant-select-selector'))
      .first();
    await expect(consumerSelector).toBeVisible();
    await consumerSelector.click();
    await this.clickVisibleOption(/컴퓨트|Compute/i);
    await expect(
      consumerItem.getByTitle(/컴퓨트|Compute/i),
      'QoS Specs 적용 대상은 컴퓨트여야 합니다.',
    ).toBeVisible();

    await submitCreateForm(
      this.page,
      dialog,
      (url, method) => method === 'POST' && /\/block-storage\/.*qos/i.test(url),
      `QoS Specs ${qosName} 생성`,
    );

    await this.openQosTab();
    const createdRow = await findTableRow(this.page, qosName);
    await expect(createdRow).toBeVisible();
    await expect(createdRow).toContainText(/컴퓨트|Compute/i);
  }

  async configureQosMetadata(qosName: string, metadata: Readonly<Record<string, string>>): Promise<void> {
    const entries = Object.entries(metadata);
    if (entries.length === 0) {
      throw new Error(`${qosName} QoS Specs에 설정할 메타데이터가 없습니다.`);
    }

    const metadataDialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .filter({ has: this.page.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i) })
      .last();
    // 입력 중 창이 저절로 닫히는 경우가 있어 창이 사라졌을 때만 다시 열어 처음부터 입력한다.
    for (let attempt = 1; ; attempt += 1) {
      try {
        await this.fillQosMetadataDialog(qosName, metadataDialog, entries);
        break;
      } catch (error) {
        if (attempt >= QOS_METADATA_ATTEMPTS || await metadataDialog.isVisible().catch(() => false)) throw error;
        console.warn(`[Cinder] ${qosName} QoS Specs 관리 창이 닫혀 다시 시도 (${attempt + 1}/${QOS_METADATA_ATTEMPTS})`);
      }
    }

    await this.openQosTab();
    const configuredRow = await findTableRow(this.page, qosName);
    for (const [key, value] of entries) {
      await expect(configuredRow).toContainText(`${key}=${value}`);
    }
  }

  private async fillQosMetadataDialog(
    qosName: string,
    metadataDialog: Locator,
    entries: readonly (readonly [string, string])[],
  ): Promise<void> {
    await this.openQosTab();
    const qosRow = await findTableRow(this.page, qosName);
    await openRowAction(this.page, qosRow, /QoS Specs 관리|Manage QoS/i);
    await expect(metadataDialog).toBeVisible({ timeout: 20_000 });

    const metadataRows = metadataDialog
      .getByRole('row')
      .filter({ has: this.page.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i) });
    await expect(metadataRows).toHaveCount(1);
    for (const [index, [key, value]] of entries.entries()) {
      if (index > 0) {
        await metadataDialog
          .getByRole('button', { name: /필드 추가|Add Field/i })
          .click({ timeout: QOS_DIALOG_ACTION_TIMEOUT_MS });
      }
      await expect(metadataRows).toHaveCount(index + 1);
      const row = metadataRows.nth(index);
      await expect(row).toBeVisible();
      await row.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i).fill(key, { timeout: QOS_DIALOG_ACTION_TIMEOUT_MS });
      await row.getByPlaceholder(/Value를 입력해 주세요|Enter Value/i).fill(value, { timeout: QOS_DIALOG_ACTION_TIMEOUT_MS });
    }

    await metadataDialog
      .getByRole('button', { name: /확인|Confirm|OK/i, exact: true })
      .click({ timeout: QOS_DIALOG_ACTION_TIMEOUT_MS });
    await expect(metadataDialog).toBeHidden({ timeout: 60_000 });
  }

  async associateQosSpec(volumeTypeName: string, qosName: string): Promise<void> {
    await this.openVolumeTypeTab();
    const volumeTypeRow = await findTableRow(this.page, volumeTypeName);
    await openRowAction(this.page, volumeTypeRow, /QoS Specs 관리|Manage QoS/i);

    const dialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .filter({ hasText: qosName })
      .last();
    await expect(dialog).toBeVisible({ timeout: 20_000 });
    const qosRow = dialog
      .getByRole('row')
      .filter({ has: this.page.getByText(qosName, { exact: true }) })
      .first();
    await expect(qosRow).toBeVisible();
    const radio = qosRow.getByRole('radio').first();
    await expect(radio).toBeEnabled();
    await radio.check();
    await expect(radio).toBeChecked();
    await dialog
      .getByRole('button', { name: /확인|Confirm|OK/i, exact: true })
      .click();
    await expect(dialog).toBeHidden({ timeout: 60_000 });
    await this.expectQosAssociated(volumeTypeName, qosName);
  }

  async expectQosAssociated(volumeTypeName: string, qosName: string): Promise<void> {
    await this.openVolumeTypeTab();
    await expect(await findTableRow(this.page, volumeTypeName)).toContainText(qosName, {
      timeout: 60_000,
    });
  }

  async disassociateQosSpec(volumeTypeName: string, qosName: string): Promise<void> {
    await this.openVolumeTypeTab();
    const volumeTypeRow = await this.optionalTableRow(volumeTypeName);
    if (!volumeTypeRow) return;

    await openRowAction(this.page, volumeTypeRow, /QoS Specs 관리|Manage QoS/i);
    const dialog = this.page
      .getByRole('dialog')
      .filter({ visible: true })
      .last();
    await expect(dialog).toBeVisible({ timeout: 20_000 });
    const selectedTag = dialog.locator('.ant-tag').filter({ hasText: qosName }).first();
    if (!await selectedTag.isVisible().catch(() => false)) {
      await dialog.getByRole('button', { name: /취소|Cancel/i }).click();
      await expect(dialog).toBeHidden();
      return;
    }

    const removeButton = selectedTag
      .locator('.btn-close, .ant-tag-close-icon, button')
      .first();
    await expect(removeButton).toBeVisible();
    const volumeTypeId = await volumeTypeRow.getAttribute('data-row-key');
    if (!volumeTypeId) throw new Error(`${volumeTypeName} 볼륨 타입 ID를 확인할 수 없습니다.`);
    await removeButton.click();
    await expect(selectedTag).toBeHidden();
    await expect(dialog.getByRole('row').filter({ has: this.page.getByText(qosName, { exact: true }) })).toBeVisible();
    const [response] = await Promise.all([
      this.page.waitForResponse(response => {
        const url = new URL(response.url());
        return response.request().method() === 'GET' && url.pathname.endsWith('/disassociate')
          && url.searchParams.get('volumeTypeId') === volumeTypeId;
      }, { timeout: 60_000 }),
      dialog.getByRole('button', { name: /확인|Confirm|OK/i, exact: true }).click(),
    ]);
    await assertContrabassResponse(response, `${volumeTypeName} QoS 연결 해제`);
    await expect(dialog).toBeHidden({ timeout: 60_000 });

    await this.openVolumeTypeTab();
    await expect(await findTableRow(this.page, volumeTypeName)).not.toContainText(qosName);
  }

  async deleteQosSpec(qosName: string): Promise<boolean> {
    await this.openQosTab();
    const row = await this.optionalTableRow(qosName);
    if (!row) return false;

    await openRowAction(this.page, row, /삭제|Delete/i);
    const modal = this.page.locator('.ant-modal:visible').last();
    await expect(modal).toBeVisible({ timeout: 10_000 });
    const acknowledgement = modal
      .locator('.ant-checkbox-wrapper, label')
      .filter({ hasText: /확인했습니다|동의/i })
      .first();
    if (await acknowledgement.isVisible().catch(() => false)) {
      const checkbox = acknowledgement.locator('input[type="checkbox"]').first();
      if (!await checkbox.isChecked().catch(() => false)) {
        await acknowledgement.click();
      }
    }

    const response = await waitForClickedDelete(this.page, () => modal
      .getByRole('button', { name: /삭제|Delete|확인|OK/i, exact: true })
      .last()
      .click());
    if (response) await assertContrabassResponse(response, `QoS Specs ${qosName} 삭제`);
    await expect(modal).toBeHidden({ timeout: 30_000 });

    await expect.poll(async () => {
      await this.openQosTab();
      return Boolean(await this.optionalTableRow(qosName));
    }, {
      timeout: 5 * 60_000,
      intervals: [1_000, 2_000, 5_000, 10_000],
    }).toBe(false);
    return true;
  }

  async createInstance(data: CinderInstanceData): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.instance);
    await this.clickListCreate();
    await this.page.waitForURL(/\/compute\/instance\/create/);
    await expect(this.page.getByText(/인스턴스 생성|Create Instance/i).first()).toBeVisible();

    await this.fillResourceName(data.name);
    if (data.projectName) await selectNovaNamedRow(this.page, data.projectName);
    await this.goToNextStep(this.resourceTable(/^이미지(?:\s|$)|^Image(?:\s|$)/i));
    await this.selectInstanceImage(data.imageName);
    await this.configureBootVolume(data.bootVolumeSizeGiB);
    if (data.volumeTypeName) await selectNovaVolumeType(this.page, data.volumeTypeName);
    await this.completeInstanceCreation(data);
  }

  async createInstanceFromVolumeSnapshot(
    snapshotName: string,
    data: Omit<CinderInstanceData, 'imageName' | 'bootVolumeSizeGiB'>,
  ): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.snapshot);
    const snapshotRow = await findTableRow(this.page, snapshotName);
    await expect(snapshotRow).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    await openRowAction(this.page, snapshotRow, /인스턴스 생성|Create Instance/i);
    await this.page.waitForURL(/\/compute\/instance\/create/);

    await this.fillResourceName(data.name);
    await this.goToNextStep();
    const snapshotSource = this.page.getByRole('radio', {
      name: /볼륨 스냅샷|Volume Snapshot/i,
    });
    await expect(snapshotSource).toBeChecked();
    await expect(
      this.page.getByRole('row').filter({ hasText: snapshotName }).first(),
    ).toBeVisible();
    await this.completeInstanceCreation(data);
  }

  async createInstanceFromBootableVolume(data: {
    name: string;
    volumeName: string;
    flavorName: string;
    networkName: string;
    subnetName: string;
    portName: string;
  }): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.instance);
    await this.clickListCreate();
    await this.page.waitForURL(/\/compute\/instance\/create/);
    await this.fillResourceName(data.name);
    await this.goToNextStep(this.bootableVolumeSource);
    await this.bootableVolumeSource.check();
    await expect(this.bootableVolumeSource).toBeChecked();
    const volumeRow = await this.searchAndSelectRow(
      this.surface, this.itemSearchInputs.first(), data.volumeName, '부팅 가능한 볼륨',
    );
    await expect(volumeRow).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    await this.completeInstanceCreation(data, { subnetName: data.subnetName, portName: data.portName });
  }

  private async completeInstanceCreation(
    data: Pick<CinderInstanceData, 'name' | 'flavorName' | 'networkName'>,
    port?: { subnetName: string; portName: string },
  ): Promise<void> {
    await this.selectInstanceFlavor(data.flavorName);
    await this.goToNextStep(this.addFixedIpButton);
    await this.addNetwork(data.networkName, port);
    await this.goToNextStep();
    await this.goToNextStep();
    if (port) await this.enableConfigDrive();
    await expect(this.instanceSubmitButton).toBeEnabled();
    await this.instanceSubmitButton.click();
    await this.page.waitForURL(/\/compute\/instance(?:\?.*)?$/);
    await expect(await findTableRow(this.page, data.name)).toBeVisible({ timeout: RESOURCE_STATUS_TIMEOUT_MS });
  }

  private async enableConfigDrive(): Promise<void> {
    if (await this.configDriveCheckbox.isVisible()) {
      await this.configDriveCheckbox.check();
      await expect(this.configDriveCheckbox).toBeChecked();
      return;
    }
    await expect(this.configDriveSwitch).toBeVisible();
    if (await this.configDriveSwitch.getAttribute('aria-checked') !== 'true') {
      await this.configDriveSwitch.click();
    }
    await expect(this.configDriveSwitch).toHaveAttribute('aria-checked', 'true');
  }

  async expectInstanceRunning(name: string): Promise<void> {
    await this.waitForApiRecord(
      CINDER_PATHS.instance,
      SERVER_LIST_API,
      name,
      '인스턴스는 ACTIVE 및 전원 RUNNING 상태여야 합니다.',
      record => this.instanceStatus(record) === 'ACTIVE' && this.instancePowerRunning(record),
      status => {
        const normalized = status.toUpperCase();
        return normalized === 'ERROR' || normalized === 'NOSTATE';
      },
    );
    await openContrabassList(this.page, CINDER_PATHS.instance);
    const row = await findTableRow(this.page, name);
    await expect(row).toContainText(/ACTIVE|활성/i);
    await expect(row).toContainText(/RUNNING/i);
  }

  async expectInstancesRunning(names: readonly string[]): Promise<void> {
    if (names.length === 0) return;
    if (names.length === 1) {
      await this.expectInstanceRunning(names[0]);
      return;
    }
    await this.waitForApiRecords(
      CINDER_PATHS.instance,
      SERVER_LIST_API,
      names,
      '인스턴스는 ACTIVE 및 전원 RUNNING 상태여야 합니다.',
      record => this.instanceStatus(record) === 'ACTIVE' && this.instancePowerRunning(record),
      status => {
        const normalized = status.toUpperCase();
        return normalized === 'ERROR' || normalized === 'NOSTATE';
      },
    );
    await openContrabassList(this.page, CINDER_PATHS.instance);
    for (const name of names) {
      const row = await findTableRow(this.page, name);
      await expect(row).toContainText(/ACTIVE|활성/i);
      await expect(row).toContainText(/RUNNING/i);
    }
  }

  async createVolume(projectName: string, data: CinderVolumeData): Promise<void> {
    try {
      await this.createVolumeOnce(projectName, data);
    } catch (error) {
      if (!(error instanceof ContrabassResponseError)
        || (!([503, 504].includes(Number(error.returnCode) || error.status))
          && !/COMMON_SERVICE_UNAVAILABLE|API 응답 시간 초과/i.test(error.message))) throw error;
      console.warn(`[Cinder] ${data.name} 생성 서비스 오류. 기존 자원 확인 후 한 번만 재시도합니다: ${error.message}`);
      await this.waitForVolumeServiceRecovery();
      if (await this.resourceExists(CINDER_PATHS.volume, data.name)) return;
      await this.createVolumeOnce(projectName, data);
    }
  }

  private async createVolumeOnce(projectName: string, data: CinderVolumeData): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volume, projectName);
    await this.clickListCreate();
    await expect(this.page.getByText(/볼륨 생성|Create Volume/i).first()).toBeVisible({
      timeout: 20_000,
    });

    if (data.nameAndSizeOnly) {
      await this.fillResourceName(data.name);
      await this.volumeSizeInput.fill(data.sizeGiB);
      await expect(this.volumeSizeInput).toHaveValue(data.sizeGiB);
    } else {
      await this.fillVolumeForm(projectName, data);
      if (data.imageName) {
        const imageSource = this.surface.getByRole('radio', { name: /이미지|Image/i }).first();
        if (await imageSource.isVisible()) {
          await imageSource.check();
          await expect(imageSource).toBeChecked();
        }
        const imageTable = this.resourceTable(/^이미지(?:\s|$)|^Image(?:\s|$)/i);
        await expect(imageTable, '볼륨 생성 이미지 표가 표시되어야 합니다.')
          .toBeVisible({ timeout: CREATE_STEP_TIMEOUT_MS });
        const imageRow = await this.searchAndSelectRow(
          imageTable,
          imageTable.getByRole('textbox', {
            name: /항목 이름 또는 값을 입력해 주세요\.?|Please enter/i,
          }).first(),
          data.imageName,
          '이미지',
        );
        await expect(imageRow).toContainText(/ACTIVE|활성/i);
      }
      await this.waitForFormReady();
      if (!data.volumeTypeName) {
        throw new Error(`${data.name} 볼륨 생성에는 볼륨 타입 이름이 필요합니다.`);
      }
      await this.selectVolumeType(data.volumeTypeName);
    }
    await this.submitVolumeCreation(projectName, data.name, Boolean(data.imageName));
  }

  private async fillVolumeForm(projectName: string, data: CinderVolumeData): Promise<void> {
    await this.fillResourceName(data.name);
    await this.selectOwnerProject(projectName);
    await this.selectAvailabilityZone(data.availabilityZone);
    await this.volumeSizeInput.fill(data.sizeGiB);
    await expect(this.volumeSizeInput).toHaveValue(data.sizeGiB);
  }

  private async submitVolumeCreation(
    projectName: string,
    name: string,
    requireImageSource = false,
  ): Promise<void> {
    try {
      const response = await submitCreateForm(
        this.page, this.surface,
        (url, method) => method === 'POST' && /\/block-storage\/volumes\/?$/.test(new URL(url).pathname),
        `볼륨 ${name} 생성`, 60_000,
      );
      if (requireImageSource) this.assertImageSourceSubmitted(response, name);
    } catch (error) {
      if (!(error instanceof Error) || error.name !== 'TimeoutError' || !error.message.includes('waitForResponse')) throw error;
      if (await this.resourceExists(CINDER_PATHS.volume, name)) return;
      throw new ContrabassResponseError(`볼륨 ${name} 생성 응답 시간 초과 및 목록에서 자원 미확인`, 504);
    }
    await openContrabassList(this.page, CINDER_PATHS.volume, projectName);
    await expect(await findTableRow(this.page, name)).toBeVisible({ timeout: RESOURCE_STATUS_TIMEOUT_MS });
  }

  private assertImageSourceSubmitted(response: Response, volumeName: string): void {
    let requestBody: { volume?: { imageId?: unknown } } | null;
    try {
      requestBody = response.request().postDataJSON() as { volume?: { imageId?: unknown } } | null;
    } catch (error) {
      throw new Error(`${volumeName} 이미지 기반 볼륨 생성 요청 payload를 읽지 못했습니다.`, { cause: error });
    }
    if (typeof requestBody?.volume?.imageId !== 'string' || requestBody.volume.imageId.trim() === '') {
      throw new Error(
        `${volumeName} 이미지 기반 볼륨 생성 요청에 imageId가 포함되어야 합니다. `
        + '이미지 행 선택 상태와 생성 요청 payload를 확인하세요.',
      );
    }
  }

  async extendVolume(name: string, sizeGiB: string): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volume);
    const row = await findTableRow(this.page, name);
    await expect(row).toContainText(/IN[-_]USE|사용 중|사용중/i);
    await openRowAction(this.page, row, '볼륨 확장');
    await this.volumeExtensionSizeInput.fill(sizeGiB);
    await expect(this.volumeExtensionSizeInput).toHaveValue(sizeGiB);
    await this.confirmButton.click();
    await expect(this.volumeExtensionSizeInput).toBeHidden();
    await expect(row).toContainText(new RegExp(`\\b${escapeRegExp(sizeGiB)}(?:\\.0)?\\s*GiB`, 'i'), {
      timeout: RESOURCE_STATUS_TIMEOUT_MS,
    });
    await expect(row).toContainText(/IN[-_]USE|사용 중|사용중/i);
  }

  async expectVolumeAvailable(name: string): Promise<void> {
    await this.waitForVolumeStatus(name, status => status === 'available', 'AVAILABLE 상태여야 합니다.');
    await this.expectVolumeRow(name, /AVAILABLE|사용 가능|사용가능/i);
  }

  async expectVolumesAvailable(names: readonly string[]): Promise<void> {
    if (names.length === 0) return;
    if (names.length === 1) {
      await this.expectVolumeAvailable(names[0]);
      return;
    }
    await this.waitForApiRecords(
      CINDER_PATHS.volume,
      VOLUME_LIST_API,
      names,
      'AVAILABLE 상태여야 합니다.',
      record => String(record.status ?? '').toLowerCase() === 'available',
    );
    await openContrabassList(this.page, CINDER_PATHS.volume);
    for (const name of names) {
      const row = await findTableRow(this.page, name);
      await expect(row).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    }
  }

  async expectBootableVolumeAvailable(name: string): Promise<void> {
    await this.waitForVolumeStatus(
      name,
      (status, record) => status === 'available' && record.bootable === true,
      'AVAILABLE 및 bootable=true 상태여야 합니다.',
    );
    await this.expectVolumeRow(name, /AVAILABLE|사용 가능|사용가능/i);
  }

  async resourceExists(path: string, name: string): Promise<boolean> {
    await openContrabassList(this.page, path);
    await this.waitForFormReady();
    return Boolean(await this.optionalTableRow(name));
  }

  private instanceStatus(record: Record<string, unknown>): string {
    return String(record.status ?? '').toUpperCase();
  }

  private instancePowerRunning(record: Record<string, unknown>): boolean {
    const power = record.osExtStsPowerState;
    return power === 1 || String(power ?? '').toUpperCase() === 'RUNNING';
  }

  private volumeAttachmentNames(record: Record<string, unknown>): string[] {
    if (!Array.isArray(record.attachments)) return [];
    return record.attachments.flatMap(item => {
      if (!item || typeof item !== 'object' || Array.isArray(item)) return [];
      const serverName = (item as { serverName?: unknown }).serverName;
      return typeof serverName === 'string' && serverName.trim() ? [serverName] : [];
    });
  }

  private async captureListHeaders(
    uiPath: string,
    apiPath: string,
  ): Promise<Record<string, string>> {
    const requestPromise = this.page.waitForRequest(request => {
      try {
        return request.method() === 'GET' && new URL(request.url()).pathname === apiPath;
      } catch {
        return false;
      }
    }, { timeout: 60_000 });
    await openContrabassList(this.page, uiPath);
    const source = (await requestPromise).headers();
    const headers: Record<string, string> = {};
    for (const name of LIST_API_HEADER_NAMES) {
      if (source[name]) headers[name] = source[name];
    }
    if (!headers.authorization) {
      const authorization = await this.authorizationFromCookie();
      if (authorization) headers.authorization = authorization;
    }
    if (!headers.authorization) {
      throw new Error(`${apiPath} 상태 확인에 필요한 인증 헤더를 확인하지 못했습니다.`);
    }
    return headers;
  }

  private async authorizationFromCookie(): Promise<string | undefined> {
    const accessToken = (await this.page.context().cookies()).find(cookie => (
      cookie.name === 'accessToken'
    ))?.value;
    return accessToken ? `Bearer ${accessToken}` : undefined;
  }

  private async currentListHeaders(
    base: Record<string, string>,
  ): Promise<Record<string, string>> {
    const headers = { ...base };
    const authorization = await this.authorizationFromCookie();
    if (authorization) headers.authorization = authorization;
    return headers;
  }

  private isListAuthError(error: unknown): boolean {
    return error instanceof ContrabassResponseError
      && (error.status === 401 || error.status === 403);
  }

  private async fetchNamedRecordsFresh(
    apiPath: string,
    headers: Record<string, string>,
    recapture: () => Promise<Record<string, string>>,
  ): Promise<{ records: Record<string, unknown>[]; headers: Record<string, string> }> {
    const next = await this.currentListHeaders(headers);
    try {
      return { records: await this.fetchNamedRecords(apiPath, next), headers: next };
    } catch (error) {
      if (!this.isListAuthError(error)) throw error;
      await extendContrabassSessionIfPrompted(this.page);
      const refreshed = await recapture();
      return { records: await this.fetchNamedRecords(apiPath, refreshed), headers: refreshed };
    }
  }

  private async fetchNamedRecords(
    apiPath: string,
    headers: Record<string, string>,
  ): Promise<Record<string, unknown>[]> {
    const endpoint = new URL(apiPath, this.page.url());
    endpoint.searchParams.set('size', '2000');
    endpoint.searchParams.set('page', '0');
    const response = await this.page.request.get(endpoint.toString(), {
      headers,
      timeout: 30_000,
    });
    if (!response.ok()) {
      throw new ContrabassResponseError(
        `${apiPath} 목록 요청이 실패했습니다. HTTP ${response.status()}`,
        response.status(),
      );
    }
    const payload = await response.json() as Record<string, unknown>;
    if (!isSuccessfulReturnCode(payload.returnCode)) {
      throw new Error(`${apiPath} returnCode가 실패입니다: ${JSON.stringify(payload.returnCode)}`);
    }
    if (!Array.isArray(payload.data)) {
      throw new Error(`${apiPath} 응답에 data 배열이 없습니다.`);
    }
    return payload.data.filter((item): item is Record<string, unknown> => (
      Boolean(item) && typeof item === 'object' && !Array.isArray(item)
    ));
  }

  private async waitForApiRecords(
    uiPath: string,
    apiPath: string,
    names: readonly string[],
    label: string,
    ready: (record: Record<string, unknown>) => boolean,
    terminal: (status: string) => boolean = status => /error|failed/i.test(status),
    timeout = RESOURCE_STATUS_TIMEOUT_MS,
  ): Promise<void> {
    let headers = await this.captureListHeaders(uiPath, apiPath);
    const pending = new Set(names);
    let failure = '';
    await expect.poll(async () => {
      await this.extendSessionIfPrompted();
      const fetched = await this.fetchNamedRecordsFresh(
        apiPath,
        headers,
        () => this.captureListHeaders(uiPath, apiPath),
      );
      headers = fetched.headers;
      const { records } = fetched;
      for (const name of [...pending]) {
        const record = records.find(item => item.name === name);
        if (!record) continue;
        const status = String(record.status ?? '');
        if (terminal(status)) {
          failure = `${name} ${label} 실패: ${status}`;
          return true;
        }
        if (ready(record)) pending.delete(name);
      }
      return pending.size === 0;
    }, {
      message: `${names.join(', ')} ${label}`,
      timeout,
      intervals: [2_000, 5_000, 10_000],
    }).toBe(true);
    if (failure) throw new Error(failure);
  }

  private async waitForApiRecord(
    uiPath: string,
    apiPath: string,
    name: string,
    label: string,
    ready: (record: Record<string, unknown>) => boolean,
    terminal: (status: string) => boolean = status => /error|failed/i.test(status),
    timeout = RESOURCE_STATUS_TIMEOUT_MS,
  ): Promise<void> {
    let headers = await this.captureListHeaders(uiPath, apiPath);
    let terminalStatus = '';
    await expect.poll(async () => {
      await this.extendSessionIfPrompted();
      const fetched = await this.fetchNamedRecordsFresh(
        apiPath,
        headers,
        () => this.captureListHeaders(uiPath, apiPath),
      );
      headers = fetched.headers;
      const { records } = fetched;
      const record = records.find(item => item.name === name);
      if (!record) return false;
      const status = String(record.status ?? '');
      if (terminal(status)) {
        terminalStatus = status;
        return true;
      }
      return ready(record);
    }, {
      message: `${name} ${label}`,
      timeout,
      intervals: [2_000, 5_000, 10_000],
    }).toBe(true);
    if (terminalStatus) {
      throw new Error(`${name} ${label} 실패: ${terminalStatus}`);
    }
  }

  private async waitForVolumeStatus(
    name: string,
    ready: (status: string, record: Record<string, unknown>) => boolean,
    label: string,
    timeout = RESOURCE_STATUS_TIMEOUT_MS,
  ): Promise<void> {
    await this.waitForApiRecord(
      CINDER_PATHS.volume,
      VOLUME_LIST_API,
      name,
      label,
      record => ready(String(record.status ?? '').toLowerCase(), record),
      status => /error|failed/i.test(status),
      timeout,
    );
  }

  private async expectVolumeRow(name: string, status: RegExp): Promise<Locator> {
    await openContrabassList(this.page, CINDER_PATHS.volume);
    const row = await findTableRow(this.page, name);
    await expect(row).toContainText(status);
    return row;
  }

  private async waitForVolumeServiceRecovery(): Promise<void> {
    const errorDialog = this.page.getByRole('dialog', { name: 'CONTRABASS 엔진 연결 오류', exact: true });
    if (await errorDialog.isVisible()) {
      await this.page.keyboard.press('Escape');
      await expect(errorDialog).toBeHidden();
    }
    await expect.poll(async () => {
      await this.extendSessionIfPrompted();
      try {
        const [response] = await Promise.all([
          this.page.waitForResponse(response => response.request().method() === 'GET'
            && new URL(response.url()).pathname === '/v1/contrabass/admin/block-storage/volumes', { timeout: 30_000 }),
          openContrabassList(this.page, CINDER_PATHS.volume),
        ]);
        await assertContrabassResponse(response, '볼륨 서비스 회복 확인');
        return true;
      } catch (error) {
        if (this.page.isClosed()) throw error;
        return false;
      }
    }, { message: '볼륨 목록 API 서비스 회복', timeout: 180_000, intervals: [5_000, 10_000, 20_000] }).toBe(true);
  }

  async expectVolumesDeletable(names: readonly string[]): Promise<void> {
    for (const name of names) {
      let deleting = false;
      await expect.poll(async () => {
        await this.extendSessionIfPrompted();
        await openContrabassList(this.page, CINDER_PATHS.volume);
        await this.waitForFormReady();
        const row = await this.optionalTableRow(name);
        if (!row) return true;
        const status = row.getByRole('cell').filter({ hasText: /^(AVAILABLE|DELETING|ERROR(?:_CREATING|_DELETING)?)$/ });
        deleting = await row.getByText('DELETING', { exact: true }).isVisible();
        return await status.count() > 0;
      }, { message: `${name} 볼륨 연결 해제 및 삭제 가능 상태 확인`, timeout: RESOURCE_STATUS_TIMEOUT_MS,
        intervals: [3_000, 5_000, 10_000] }).toBe(true);
      if (deleting) {
        await expect.poll(() => this.resourceExists(CINDER_PATHS.volume, name), {
          message: `${name} 진행 중인 볼륨 삭제 완료`, timeout: 15 * 60_000, intervals: [3_000, 5_000, 10_000],
        }).toBe(false);
      }
    }
  }

  async attachVolume(instanceName: string, volumeName: string): Promise<void> {
    const maxAttempts = 2;
    for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
      let submitted = false;
      try {
        await openContrabassList(this.page, CINDER_PATHS.instance);
        const instanceRow = await findTableRow(this.page, instanceName);
        await openRowAction(this.page, instanceRow, /볼륨 추가|Add Volume/i);

        const dialog = this.page
          .getByRole('dialog')
          .filter({ visible: true })
          .filter({ has: this.page.getByRole('button', { name: /연결|Attach/i }) })
          .last();
        await expect(dialog).toBeVisible({ timeout: 20_000 });
        const modalPanel = dialog.locator('.ant-modal').filter({ visible: true }).first();
        if (await modalPanel.isVisible()) await expect(modalPanel).not.toHaveClass(/ant-zoom-(?:enter|leave)/);
        await this.waitForFormReady();
        const volumeRow = dialog
          .getByRole('row')
          .filter({ has: this.page.getByText(volumeName, { exact: true }) })
          .first();
        await expect(volumeRow).toBeVisible({ timeout: 60_000 });
        await this.selectRowControl(volumeRow, '볼륨', volumeName);

        submitted = true;
        const responsePromise = this.page.waitForResponse(response => (
          response.request().method() === 'POST'
          && /\/block-storage\/volumes\/[^/]+\/server\/[^/]+\/action\/attach-server$/.test(
            new URL(response.url()).pathname,
          )
        ), { timeout: 60_000 });
        const [response] = await Promise.all([
          responsePromise, dialog.getByRole('button', { name: /연결|Attach/i, exact: true }).last().click(),
        ]);
        await assertContrabassResponse(response, `${volumeName} 볼륨 연결`);
        await expect(this.page
          .getByText(/볼륨 연결 요청 성공|Volume attachment request succeeded/i, { exact: true })
          .filter({ visible: true })
          .last(), `${instanceName} 인스턴스의 ${volumeName} 볼륨 연결 성공 알림`)
          .toBeVisible({ timeout: 60_000 });
        await expect(dialog).toBeHidden({ timeout: 120_000 });
        await this.expectVolumeAttachedToInstances(volumeName, [instanceName]);
        return;
      } catch (error) {
        const retryable = error instanceof ContrabassResponseError
          && ([409, 429].includes(error.status) || error.status >= 500 || /service is unavailable|temporar/i.test(error.message));
        if (attempt === maxAttempts || this.page.isClosed() || (submitted && !retryable)) throw error;
        console.warn(`[Cinder] ${instanceName} ← ${volumeName} 연결 상태 확인 후 재시도: ${error instanceof Error ? error.message : String(error)}`);
        await this.page.keyboard.press('Escape');
        await openContrabassList(this.page, CINDER_PATHS.volume);
        const volume = await this.optionalTableRow(volumeName);
        if (volume && await volume.getByText(new RegExp(escapeRegExp(instanceName))).isVisible()) {
          await this.expectVolumeAttachedToInstances(volumeName, [instanceName]);
          return;
        }
      }
    }
  }

  async expectVolumeAttachedToInstances(
    volumeName: string,
    instanceNames: readonly string[],
  ): Promise<void> {
    await this.waitForVolumeStatus(
      volumeName,
      (status, record) => status === 'in-use' && instanceNames.every(instanceName => (
        this.volumeAttachmentNames(record).includes(instanceName)
      )),
      `연결 인스턴스 ${instanceNames.join(', ')} 상태여야 합니다.`,
      5 * 60_000,
    );
    const row = await this.expectVolumeRow(volumeName, /IN[-_]USE|사용 중|사용중/i);
    for (const instanceName of instanceNames) {
      await expect(row).toContainText(instanceName, { timeout: 120_000 });
    }
  }

  async expectInstanceAttachedVolumes(
    instanceName: string,
    volumes: readonly AttachedVolume[],
  ): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.instance);
    const instanceRow = await findTableRow(this.page, instanceName);
    const detailLink = instanceRow.getByRole('link', { name: instanceName, exact: true }).first();
    if (await detailLink.isVisible().catch(() => false)) {
      await detailLink.click();
    } else {
      await instanceRow.getByText(instanceName, { exact: true }).first().click();
    }

    const volumeTab = this.page.getByRole('tab', { name: /볼륨|Volume/i }).first();
    await expect(volumeTab).toBeVisible({ timeout: 20_000 });
    await volumeTab.click();
    await expect.poll(async () => {
      let complete = true;
      for (const volume of volumes) {
        const row = this.page.getByRole('row').filter({ has: this.page.getByText(volume.name, { exact: true }) }).first();
        const text = await row.isVisible() ? await row.innerText() : '';
        if (!/IN[-_]USE/.test(text) || !new RegExp(`\\b${escapeRegExp(volume.sizeGiB)}(?:\\.0)?\\s*GiB`).test(text)) complete = false;
      }
      if (!complete) {
        await this.page.reload({ waitUntil: 'domcontentloaded' });
        await waitForContrabassReady(this.page);
        await expect(volumeTab).toBeVisible({ timeout: 30_000 });
        await volumeTab.click();
        await this.waitForFormReady();
      }
      return complete;
    }, { message: `${instanceName} 연결 볼륨 상태·용량 갱신`, timeout: 120_000, intervals: [5_000, 10_000] }).toBe(true);
    for (const volume of volumes) {
      const row = this.page
        .getByRole('row')
        .filter({ has: this.page.getByText(volume.name, { exact: true }) })
        .first();
      await expect(row).toBeVisible({ timeout: 120_000 });
      await expect(row).toContainText(/IN[-_]USE|사용 중|사용중/i);
      await expect(row).toContainText(new RegExp(`${volume.sizeGiB}(?:\\.0)?\\s*GiB`, 'i'));
    }
  }

  async createSnapshotFromAttachedRootVolume(
    instanceName: string,
    snapshotName: string,
  ): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volume);
    const search = this.itemSearchInputs.first();
    await this.searchList(search, instanceName);
    const rootAttachment = new RegExp(`/dev/vda\\s+on\\s+${escapeRegExp(instanceName)}`);
    const rows = this.page
      .getByRole('row')
      .filter({ has: this.page.getByRole('cell', { name: rootAttachment }) });
    await expect(rows).toHaveCount(1);
    await this.createSnapshotFromRow(rows.first(), snapshotName);
  }

  async createSnapshotFromVolume(volumeName: string, snapshotName: string): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volume);
    const volumeRow = await findTableRow(this.page, volumeName);
    await expect(volumeRow).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    await this.createSnapshotFromRow(volumeRow, snapshotName);
  }

  async expectSnapshotAvailable(name: string): Promise<void> {
    await this.waitForApiRecord(
      CINDER_PATHS.snapshot,
      SNAPSHOT_LIST_API,
      name,
      '스냅샷은 AVAILABLE 상태여야 합니다.',
      record => String(record.status ?? '').toLowerCase() === 'available',
    );
    await openContrabassList(this.page, CINDER_PATHS.snapshot);
    const row = await findTableRow(this.page, name);
    await expect(row).toContainText(/AVAILABLE|사용 가능|사용가능/i);
  }

  async createVolumeFromSnapshot(
    snapshotName: string,
    projectName: string,
    data: CinderVolumeData,
  ): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.snapshot, projectName);
    const snapshotRow = await findTableRow(this.page, snapshotName);
    await expect(snapshotRow).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    await openRowAction(this.page, snapshotRow, /볼륨 생성|Create Volume/i);
    await expect(this.page.getByText(/볼륨 생성|Create Volume/i).first()).toBeVisible();
    await this.waitForFormReady();
    await this.fillResourceName(data.name);
    await this.volumeSizeInput.fill(data.sizeGiB);
    await expect(this.volumeSizeInput).toHaveValue(data.sizeGiB);
    await this.submitVolumeCreation(projectName, data.name);
    await this.expectVolumeAvailable(data.name);
  }

  async createImageFromVolume(volumeName: string, imageName: string): Promise<string> {
    await openContrabassList(this.page, CINDER_PATHS.volume);
    const volumeRow = await findTableRow(this.page, volumeName);
    await expect(volumeRow).toContainText(/AVAILABLE|사용 가능|사용가능/i);
    await openRowAction(this.page, volumeRow, /볼륨으로 이미지 생성|Create Image/i);

    const createImageOption = this.page
      .getByText(/생성 이미지|Create Image/i, { exact: true })
      .filter({ visible: true })
      .first();
    if (await createImageOption.isVisible().catch(() => false)) {
      await createImageOption.click();
    }

    const imageNameInput = this.page
      .getByRole('textbox', { name: /이미지를 입력해 주세요\.?/ })
      .filter({ visible: true })
      .first();
    await expect(imageNameInput).toBeVisible({ timeout: 20_000 });
    await this.fillResourceName(imageName, imageNameInput);

    const formatSelector = this.page.getByText('Raw', { exact: true })
      .filter({ visible: true }).last();
    await expect(formatSelector).toBeVisible();
    await formatSelector.click();
    await this.clickVisibleOption(/^QCOW2$/i);

    const responsePromise = this.page.waitForResponse(response => (
      response.request().method() === 'POST'
      && new URL(response.url()).pathname.includes('/block-storage/volumes/')
      && (response.request().postData() ?? '').includes(imageName)
    ), { timeout: 60_000 });
    const [response] = await Promise.all([
      responsePromise,
      this.page
        .getByRole('button', { name: /확인|Confirm|OK/i, exact: true })
        .filter({ visible: true })
        .last()
        .click(),
    ]);
    const payload = await assertContrabassResponse(response, `${imageName} 볼륨 기반 이미지 생성`);
    await expect(imageNameInput).toBeHidden({ timeout: 60_000 });
    const imageId = this.createdImageId(payload);
    if (!imageId) {
      throw new Error(`${imageName} 생성 응답에서 이미지 ID를 확인할 수 없습니다.`);
    }
    return imageId;
  }

  async expectImageActive(projectName: string, imageName: string, imageId: string): Promise<void> {
    const headers = await captureImageApiHeaders(this.page, projectName);
    await waitForImageApiActive(this.page, headers, imageId, imageName);
    await refreshAndFindActiveImage(this.page, projectName, imageName);
  }

  private createdImageId(payload: Record<string, unknown>): string | undefined {
    const data = payload.data;
    if (!data || typeof data !== 'object' || Array.isArray(data)) return undefined;
    const nested = data as Record<string, unknown>;
    const records = [nested, ...Object.values(nested)];
    for (const value of records) {
      if (!value || typeof value !== 'object' || Array.isArray(value)) continue;
      const record = value as Record<string, unknown>;
      for (const key of ['imageId', 'image_id']) {
        if (typeof record[key] === 'string' && record[key].trim()) return record[key].trim();
      }
    }
    return typeof nested.id === 'string' && nested.id.trim() ? nested.id.trim() : undefined;
  }

  private async openVolumeTypeTab(): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volumeType);
    const tab = this.page.getByRole('tab', { name: /볼륨 타입|Volume Type/i }).first();
    await expect(tab).toBeVisible();
    if (await tab.getAttribute('aria-selected') !== 'true') await tab.click();
    await waitForContrabassListReady(this.page);
  }

  private async openQosTab(): Promise<void> {
    await openContrabassList(this.page, CINDER_PATHS.volumeType);
    const tab = this.page.getByRole('tab', { name: /QoS Specs/i }).first();
    await expect(tab).toBeVisible();
    if (await tab.getAttribute('aria-selected') !== 'true') await tab.click();
    await waitForContrabassListReady(this.page);
  }

  private async clickListCreate(): Promise<void> {
    if (await this.listCreateButton.last().isVisible().catch(() => false)) {
      await expect(this.listCreateButton.last()).toBeEnabled();
      await this.listCreateButton.last().click();
      return;
    }
    await clickListCreate(this.page);
  }

  private async waitForFormReady(): Promise<void> {
    await this.surface.evaluate(() => new Promise<void>(resolve => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve()));
    }));
    await expect(this.loadingControls, '비동기 입력 항목 로딩 완료').toHaveCount(0, { timeout: 120_000 });
  }

  private async extendSessionIfPrompted(): Promise<void> {
    if (!await this.sessionDialog.isVisible()) return;
    await this.sessionDialog.getByRole('button', { name: '연장', exact: true }).click();
    await expect(this.sessionDialog).toBeHidden();
  }

  private async goToNextStep(destination?: Locator): Promise<void> {
    const maxAttempts = destination ? 2 : 1;
    for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
      if (destination && await destination.isVisible()) return;
      await this.waitForFormReady();
      await expect(this.formErrors, '다음 단계 이동 전 필수 입력 오류 확인').toHaveCount(0);
      await expect(this.nextButton).toBeEnabled({ timeout: CREATE_STEP_TIMEOUT_MS });
      await this.nextButton.click();
      await this.waitForFormReady();
      if (!destination) return;
      try {
        await destination.waitFor({ state: 'visible', timeout: 10_000 });
        return;
      } catch (error) {
        if (attempt === maxAttempts || this.page.isClosed()) throw error;
        console.warn('[Cinder] 다음 단계가 표시되지 않아 입력 상태 확인 후 다시 이동합니다.');
      }
    }
  }

  private async selectInstanceImage(imageName: string): Promise<void> {
    const imageTable = this.resourceTable(/^이미지(?:\s|$)|^Image(?:\s|$)/i);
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

  private resourceTable(columnHeader: string | RegExp): Locator {
    return this.surface
      .locator('.ant-table-wrapper, .ant-pro-table')
      .filter({ visible: true })
      .filter({ has: this.page.getByRole('columnheader', { name: columnHeader }) })
      .first();
  }

  private async configureBootVolume(sizeGiB: string): Promise<void> {
    const sizeInput = this.page
      .getByRole('spinbutton', { name: /볼륨을 입력해 주세요\.?/ })
      .first();
    await expect(sizeInput).toBeVisible();
    await sizeInput.fill(sizeGiB);
    await expect(sizeInput).toHaveValue(sizeGiB);

    const checkbox = this.page
      .getByRole('checkbox', { name: /인스턴스와 일괄 삭제|Delete.*instance/i })
      .first();
    const switchControl = this.page
      .getByText(/인스턴스와 일괄 삭제|Delete.*instance/i, { exact: true })
      .locator('xpath=ancestor::*[.//*[@role="switch"]][1]')
      .getByRole('switch')
      .first();
    if (await checkbox.isVisible().catch(() => false)) {
      if (!await checkbox.isChecked()) await checkbox.check();
      await expect(checkbox).toBeChecked();
    } else {
      await expect(switchControl).toBeVisible();
      if (await switchControl.getAttribute('aria-checked') !== 'true') {
        await switchControl.click();
      }
      await expect(switchControl).toHaveAttribute('aria-checked', 'true');
    }
  }

  private async selectInstanceFlavor(flavorName: string): Promise<void> {
    const flavorTable = this.resourceTable(/^인스턴스 유형(?:\s|$)|^Flavor(?:\s|$)/i);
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

  private async addNetwork(
    networkName: string,
    port?: { subnetName: string; portName: string },
  ): Promise<void> {
    await expect(this.addFixedIpButton).toBeEnabled({ timeout: CREATE_STEP_TIMEOUT_MS });
    await this.addFixedIpButton.click();
    const search = this.itemSearchInputs;
    const floating = this.page
      .locator('.ant-modal, .ant-drawer, [role="dialog"]')
      .filter({ visible: true })
      .filter({ has: search })
      .last();
    const closesAfterSubmit = await floating.isVisible().catch(() => false);
    const container = closesAfterSubmit
      ? floating
      : this.surface;
    const selectionSearch = container.locator(this.itemSearchInputs).filter({ visible: true }).first();
    if (port) {
      const portMode = container.getByRole('radio', { name: /^포트 지정(?:\s|$)/ });
      await portMode.check();
      await expect(portMode).toBeChecked();
    }
    await this.searchAndSelectRow(container, selectionSearch, networkName, 'VPC 세그먼트');
    if (port) {
      const next = container.getByRole('button', { name: '다음', exact: true }).filter({ visible: true }).last();
      await next.click();
      await this.waitForFormReady();
      await this.searchAndSelectRow(container, selectionSearch, port.subnetName, '서브넷');
      await next.click();
      await this.waitForFormReady();
      await this.searchAndSelectRow(container, selectionSearch, port.portName, '포트');
    }
    const submit = container.getByRole('button', { name: /추가|Add/i, exact: true }).last();
    await expect(submit).toBeEnabled();
    await submit.click();
    if (closesAfterSubmit) await expect(floating).toBeHidden({ timeout: 30_000 });
    await this.waitForFormReady();
  }

  private async searchAndSelectRow(
    root: Locator,
    search: Locator,
    name: string,
    resourceLabel: string,
  ): Promise<Locator> {
    await this.waitForFormReady();
    const row = root.getByRole('row').filter({ has: this.page.getByText(name, { exact: true }) }).first();
    if (resourceLabel === '이미지' || !await row.isVisible()) {
      await expect(search, `${resourceLabel} 검색 입력`).toBeVisible({ timeout: CREATE_STEP_TIMEOUT_MS });
      await expect(search).toBeEnabled();
      const maxAttempts = resourceLabel === '이미지' ? 2 : 1;
      for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
        await search.click();
        await search.fill('');
        await search.fill(name);
        await expect(search).toHaveValue(name);
        await search.press('Enter');
        try {
          await expect(row, `${resourceLabel} ${name} 검색 결과`).toBeVisible({ timeout: CREATE_STEP_TIMEOUT_MS });
          break;
        } catch (error) {
          if (attempt === maxAttempts || this.page.isClosed()) throw error;
          console.warn(`[Cinder] ${name} 이미지 검색 결과가 없어 입력을 다시 적용합니다.`);
          await this.waitForFormReady();
        }
      }
    }
    await this.selectRowControl(row, resourceLabel, name);
    return row;
  }

  private async selectRowControl(
    row: Locator,
    resourceLabel: string,
    name: string,
  ): Promise<void> {
    const semantic = row.getByRole('radio').or(row.getByRole('checkbox')).first();
    const control = await semantic.count() ? semantic : row.getByLabel('', { exact: true }).first();
    await expect(control, `${resourceLabel} ${name} 선택 컨트롤`).toBeEnabled();
    if (await control.isChecked()) return;
    const candidates = [control, control.locator('xpath=ancestor::label[1]'), row.getByRole('cell').first()];
    for (const candidate of candidates) {
      if (!await candidate.isVisible()) continue;
      try {
        await candidate.click({ timeout: 5_000 });
        await expect.poll(async () => await control.isChecked()
          || await row.getAttribute('aria-selected') === 'true'
          || /ant-table-row-selected/.test(await row.getAttribute('class') ?? '')
          || await row.locator('.ant-checkbox-checked').count() > 0,
        { timeout: 2_000, intervals: [50, 100, 250] }).toBe(true);
        return;
      } catch (error) {
        if (this.page.isClosed()) throw error;
      }
    }
    await expect(control, `${resourceLabel} ${name}: 라디오·라벨·선택 셀 클릭 후에도 선택되지 않았습니다.`).toBeChecked();
  }

  private async selectOwnerProject(projectName: string): Promise<void> {
    const item = this.page
      .locator('.ant-form-item, .form-item')
      .filter({ hasText: /소유 프로젝트|Owner Project/i })
      .first();
    await expect(item).toBeVisible();
    const selector = item.locator('.ant-select-selector').first();
    const disabled = await item.locator('.ant-select-disabled').count() > 0;
    if (disabled) {
      await expect(item).toContainText(projectName);
      return;
    }
    await selector.click();
    await this.clickVisibleOption(new RegExp(`^${escapeRegExp(projectName)}$`));
    await expect(item).toContainText(projectName);
  }

  private async selectAvailabilityZone(preferredZone?: string): Promise<void> {
    const item = this.page
      .locator('.ant-form-item, .form-item')
      .filter({ hasText: /가용성 존|Availability Zone/i })
      .first();
    await expect(item).toBeVisible();
    const selectedValue = item.locator('.ant-select-selection-item').first();
    if (!preferredZone && await selectedValue.isVisible().catch(() => false)) return;
    if (preferredZone && await item.getByText(preferredZone, { exact: true }).isVisible()) return;
    const selector = item.locator('.ant-select-selector').first();
    await expect(selector).toBeEnabled();
    await selector.click();
    const dropdown = this.page.locator('.ant-select-dropdown:visible').last();
    await expect(dropdown).toBeVisible();
    if (preferredZone) {
      const preferredOption = dropdown.getByText(preferredZone, { exact: true }).filter({ visible: true }).first();
      await expect(preferredOption).toBeVisible();
      await preferredOption.click();
      await expect(item).toContainText(preferredZone);
    } else {
      const option = dropdown.locator('.ant-select-item-option:not(.ant-select-item-option-disabled)')
        .filter({ visible: true }).first();
      await expect(option).toBeVisible();
      const selectedName = (await option.innerText()).trim();
      await option.click();
      await expect(item).toContainText(selectedName);
    }
    await expect(dropdown).toBeHidden();
    await this.waitForFormReady();
  }

  private async selectVolumeType(volumeTypeName: string): Promise<void> {
    const table = this.page
      .locator('.ant-table')
      .filter({ visible: true })
      .filter({ hasText: /스토리지 백엔드|Storage Backend/i })
      .last();
    await expect(table).toBeVisible({ timeout: 120_000 });
    const search = table.locator(this.itemSearchInputs).first();
    if (await search.isVisible()) await this.searchList(search, volumeTypeName);
    const row = table.getByRole('row')
      .filter({ has: this.page.getByText(volumeTypeName, { exact: true }) }).first();
    await expect(row).toBeVisible({ timeout: RESOURCE_STATUS_TIMEOUT_MS });
    await this.selectRowControl(row, '볼륨 타입', volumeTypeName);
  }

  private async createSnapshotFromRow(row: Locator, snapshotName: string): Promise<void> {
    await openRowAction(this.page, row, /볼륨 스냅샷 생성|Create Volume Snapshot/i);
    await expect(this.snapshotCreateHeading).toBeVisible({ timeout: 20_000 });
    const dialog = this.page.getByRole('dialog').filter({ visible: true })
      .filter({ has: this.snapshotCreateHeading }).last();
    const isModal = await dialog.isVisible();
    if (!isModal) await this.page.waitForURL(url => url.pathname === CINDER_PATHS.snapshotCreate);
    const surface = isModal ? dialog : this.surface;
    await this.fillResourceName(snapshotName, surface.getByPlaceholder(/이름을 입력해 주세요\.?/).first());
    await submitCreateForm(
      this.page,
      surface,
      (url, method) => method === 'POST'
        && /\/block-storage\/volumes\/snapshots(?:\?|$)/.test(url),
      `볼륨 스냅샷 ${snapshotName} 생성`,
      60_000,
    );
    if (isModal) await expect(dialog).toBeHidden();
    await openContrabassList(this.page, CINDER_PATHS.snapshot);
    await expect(await findTableRow(this.page, snapshotName)).toBeVisible();
  }

  private async enableFormToggle(
    surface: Locator,
    label: RegExp,
    required: boolean,
  ): Promise<void> {
    const item = surface.locator('.ant-form-item, .form-item').filter({ hasText: label }).first();
    const switchControl = item.getByRole('switch').first();
    const checkbox = item.getByRole('checkbox').first();
    const control = await switchControl.isVisible().catch(() => false) ? switchControl : checkbox;
    if (!await control.isVisible().catch(() => false)) {
      if (required) {
        throw new Error(`볼륨 타입 생성 화면에서 ${label} 설정을 찾지 못했습니다.`);
      }
      return;
    }
    const checked = await control.getAttribute('aria-checked') === 'true'
      || await control.isChecked().catch(() => false);
    if (!checked) await control.click();
    await expect.poll(async () => (
      await control.getAttribute('aria-checked') === 'true'
      || await control.isChecked().catch(() => false)
    ), { timeout: 10_000 }).toBe(true);
  }

  private async selectStorageBackend(
    surface: Locator,
    storageBackendName?: string,
  ): Promise<void> {
    const namedCombobox = surface.getByRole('combobox', {
      name: /스토리지 백엔드|Storage Backend/i,
    }).first();
    const backendItem = surface.locator('.ant-form-item, .form-item')
      .filter({ hasText: /스토리지 백엔드|Storage Backend/i })
      .first();
    const fallbackCombobox = backendItem
      .getByRole('combobox')
      .or(backendItem.locator('.ant-select-selector'))
      .first();
    const combobox = await namedCombobox.isVisible().catch(() => false)
      ? namedCombobox
      : fallbackCombobox;
    await expect(combobox, '스토리지 백엔드 선택').toBeVisible({ timeout: 10_000 });
    await combobox.click();

    const roleOptions = this.page.getByRole('option').filter({ visible: true });
    const dropdownOptions = this.page
      .locator('.ant-select-dropdown:visible .ant-select-item-option:not(.ant-select-item-option-disabled)');
    const options = await roleOptions.first().isVisible().catch(() => false)
      ? roleOptions
      : dropdownOptions;
    await expect(options.first()).toBeVisible({ timeout: 10_000 });
    const requested = storageBackendName?.replace(/\s+/g, ' ').trim().toLocaleLowerCase();
    const availableOptions = (await options.allInnerTexts()).map(option => option.trim());
    const normalizedOptions = availableOptions
      .map(option => option.replace(/\s+/g, ' ').toLocaleLowerCase());
    let selectedIndex = 0;
    if (requested) {
      selectedIndex = normalizedOptions.findIndex(option => option === requested);
      if (selectedIndex === -1) {
        selectedIndex = normalizedOptions.findIndex(option => option.includes(requested));
      }
      if (selectedIndex === -1) {
        throw new Error(
          `요청한 스토리지 백엔드 "${storageBackendName}"과 일치하는 옵션이 없습니다. 선택 가능: ${availableOptions.join(', ')}`,
        );
      }
    }
    await options.nth(selectedIndex).click();
  }

  private async fillVisibleKeyValues(
    surface: Locator,
    metadata: Readonly<Record<string, string>>,
  ): Promise<void> {
    const keyInput = surface.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i).first();
    if (!await keyInput.isVisible().catch(() => false)) return;

    const rows = surface
      .getByRole('row')
      .filter({ has: this.page.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i) });
    const entries = Object.entries(metadata);
    for (const [index, [key, value]] of entries.entries()) {
      if (index > 0) {
        const addField = surface.getByRole('button', { name: /필드 추가|Add Field/i });
        if (await addField.isVisible().catch(() => false)) await addField.click();
      }
      const row = (await rows.first().isVisible().catch(() => false))
        ? rows.nth(Math.min(index, await rows.count() - 1))
        : surface;
      await row.getByPlaceholder(/Key를 입력해 주세요|Enter Key/i).last().fill(key);
      await row.getByPlaceholder(/Value를 입력해 주세요|Enter Value/i).last().fill(value);
    }
  }

  private async fillResourceName(name: string, input: Locator = this.resourceNameInput): Promise<void> {
    assertValidCinderResourceName(name);
    await input.fill(name);
    await expect(input, `Cinder 자원명 입력 확인: ${name}`).toHaveValue(name);
  }

  private async clickVisibleOption(name: string | RegExp): Promise<void> {
    const roleOption = this.page.getByRole('option', { name }).filter({ visible: true }).first();
    if (await roleOption.isVisible().catch(() => false)) {
      await roleOption.click();
      return;
    }
    const option = this.page
      .locator('.ant-select-dropdown:visible .ant-select-item-option')
      .filter({ hasText: name })
      .first();
    await expect(option).toBeVisible({ timeout: 10_000 });
    await option.click();
  }

  private async searchList(search: Locator, value: string): Promise<void> {
    await expect(search).toBeVisible({ timeout: 20_000 });
    await search.fill(value);
    await search.press('Enter');
    await waitForContrabassListReady(this.page);
    await this.waitForFormReady();
  }

  private async optionalTableRow(name: string): Promise<Locator | undefined> {
    const search = this.page.locator([
      '.ant-input-search input',
      '.table-search input',
      'input[placeholder*="항목 이름"]',
      'input[placeholder*="Please enter"]',
    ].join(', ')).first();
    if (await search.isVisible().catch(() => false)) await this.searchList(search, name);
    const row = this.page.locator('tbody tr').filter({ has: this.page.getByText(name, { exact: true }) }).first();
    return await row.isVisible().catch(() => false) ? row : undefined;
  }
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}
