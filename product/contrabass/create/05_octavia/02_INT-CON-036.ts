import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  requireMetadataImageName,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { findTableRow } from '../../ui/table';
import {
  createOctaviaBackendInstance,
  createThresholdLoadBalancer,
} from './octavia-ui';

export async function verifyThresholdAutoscalingLoadBalancer(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = TEST_ENV.projectName;
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const volumeTypeName = requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  const imageName = requireMetadataImageName();


  const instanceName = generateResourceName('scale');
  await step(1, 3, '백엔드 인스턴스 scale 생성 요청', async () => {
    detail({ name: instanceName, project: projectName, image: imageName, flavor: flavorName, network: networkName });
    await createOctaviaBackendInstance(page, {
      name: instanceName,
      imageName,
      flavorName,
      networkName,
      subnetName,
      securityGroupName,
      volumeTypeName,
    }, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE3_NAME, instanceName);
    resource('CREATED', 'instance', instanceName);
    await captureStep(page, testInfo, 'INT-CON-036-instance-created');
  });

  await step(2, 3, '백엔드 인스턴스 ACTIVE / RUNNING 확인', async () => {
    await waitForInstancesReadyByApi(page, [instanceName], projectName);
    await findTableRow(page, instanceName);
    await captureStep(page, testInfo, 'INT-CON-036-instance-active');
  });

  const lbName = generateResourceName('lbt');
  await step(3, 3, '임계치 오토스케일링 로드밸런서 생성', async () => {
    detail({ name: lbName, member: instanceName, scaleIn: 'CPU 30% 1분 1대', scaleOut: 'CPU 50% 1분 3대' });
    await createThresholdLoadBalancer(page, {
      name: lbName,
      networkName,
      subnetName,
      memberNames: [instanceName],
      referenceInstanceName: instanceName,
      imageName,
      flavorName,
      scaleInCpu: '30',
      scaleOutCpu: '50',
      scaleInDuration: '1',
      scaleOutDuration: '1',
      scaleInCount: '1',
      scaleOutCount: '3',
    }, projectName);
    saveIdsEnv(IDS_KEYS.OCTAVIA_THRESHOLD_LB_NAME, lbName);
    resource('CREATED', 'load_balancer', lbName);
    // 프로비저닝 ACTIVE는 여기서 기다리지 않고, scale 웹콘솔 진입 전·INT-CON-064 리스너 추가 전에 확인한다.
    await captureStep(page, testInfo, 'INT-CON-036-success');
  });
}
