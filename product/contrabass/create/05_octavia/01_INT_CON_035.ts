import {
  type Page,
  type TestInfo,
} from '@playwright/test';

import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  requireMetadataImageName,
  saveIdsEnv,
} from '../../support/env';
import { switchProject } from '../../utils';
import {
  createOctaviaBackendInstance,
  createRoundRobinLoadBalancer,
  waitInstanceActive,
  waitLoadBalancerReady,
} from './octavia-ui';

export async function verifyRoundRobinLoadBalancer(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const projectName = requireIdsEnv(IDS_KEYS.PROJECT_NAME);
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);
  const subnetName = requireIdsEnv(IDS_KEYS.DHCP_SUBNET_NAME);
  const securityGroupName = requireIdsEnv(IDS_KEYS.SG_NAME);
  const volumeTypeName = requireIdsEnv(IDS_KEYS.VOLUME_TYPE_NAME);
  const imageName = requireMetadataImageName();

  await switchProject(page, projectName);

  const instance1 = generateResourceName('lb1');
  const instance2 = generateResourceName('lb2');
  await createOctaviaBackendInstance(page, {
    name: instance1,
    imageName,
    flavorName,
    networkName,
    subnetName,
    securityGroupName,
    volumeTypeName,
  }, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE1_NAME, instance1);
  await captureStep(page, testInfo, 'INT_CON_035-instance1-created');

  await createOctaviaBackendInstance(page, {
    name: instance2,
    imageName,
    flavorName,
    networkName,
    subnetName,
    securityGroupName,
    volumeTypeName,
  }, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_INSTANCE2_NAME, instance2);
  await captureStep(page, testInfo, 'INT_CON_035-instance2-created');

  await waitInstanceActive(page, instance1, projectName);
  await captureStep(page, testInfo, 'INT_CON_035-instance1-active');
  await waitInstanceActive(page, instance2, projectName);
  await captureStep(page, testInfo, 'INT_CON_035-instance2-active');

  const lbName = generateResourceName('lbd');
  await createRoundRobinLoadBalancer(page, {
    name: lbName,
    networkName,
    subnetName,
    memberNames: [instance1, instance2],
    referenceInstanceName: instance1,
  }, projectName);
  saveIdsEnv(IDS_KEYS.OCTAVIA_LB_NAME, lbName);
  await waitLoadBalancerReady(page, lbName, projectName);
  await captureStep(page, testInfo, 'INT_CON_035-success');
}
