import {
  relative,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  BACK,
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  CONTRABASS_FLOWS,
  CONTRABASS_IMAGE_UPLOAD_LABEL,
  CONTRABASS_INDIVIDUAL_SCENARIO_LABEL,
  CONTRABASS_RESOURCE_INFO_LABEL,
  containsContrabassSpec,
  contrabassRunnerOptions,
  contrabassScenarioDirectories,
  contrabassSpecFiles,
  contrabassSpecLabel,
} from './config.mjs';
import {
  promptContrabassImageUpload,
} from './image-upload.mjs';
import {
  chooseContrabassUploadedImage,
  showContrabassResourceInfo,
} from './resource-info.mjs';

async function selectAction(input) {
  stdout.write('\n▶ CONTRABASS 메뉴\n\n');
  stdout.write('테스트 실행\n');
  stdout.write('[1] 생성\n');
  stdout.write('[2] 삭제\n\n');
  stdout.write('관리 메뉴\n');
  stdout.write(`[3] ${CONTRABASS_RESOURCE_INFO_LABEL}\n`);
  stdout.write(`[4] ${CONTRABASS_IMAGE_UPLOAD_LABEL}\n\n`);
  stdout.write('[0] 이전 메뉴로 돌아가기\n\n');

  const answer = (await input.question('Select> ')).trim();
  if (answer === '0') return BACK;
  if (answer === '1') return CONTRABASS_FLOWS[0];
  if (answer === '2') return CONTRABASS_FLOWS[1];
  if (answer === '3') return CONTRABASS_RESOURCE_INFO_LABEL;
  if (answer === '4') return CONTRABASS_IMAGE_UPLOAD_LABEL;
  throw new Error(`❌ 잘못된 선택입니다: ${answer}`);
}

/*
 * 생성 흐름에서 일괄 실행하지 않고 개별 시나리오로만 실행하는 모듈.
 * 08_management는 유지보수 모드 등 호스트에 영향을 주는 시나리오라 하나씩 골라 실행한다.
 */
const INDIVIDUAL_ONLY_CREATE_MODULES = ['08_management'];

function isIndividualOnlyModule(flow, scenario) {
  return flow.directory === 'create' && INDIVIDUAL_ONLY_CREATE_MODULES.includes(scenario);
}

/** 모듈 안의 시나리오 하나를 고른다. 반환: 실행할 spec 경로 또는 BACK. */
async function selectSpecInModule(input, scenarioPath, scenario, showTitle, rootDir, flow) {
  const specs = contrabassSpecFiles(resolve(scenarioPath, scenario));
  if (specs.length === 0) {
    stdout.write(
      `\n${color.yellow}ℹ️ ${scenario}에 개별 실행할 시나리오가 없습니다.${color.reset}\n\n`,
    );
    await input.question('[Enter] 계속 진행');
    return BACK;
  }

  const labels = specs.map(contrabassSpecLabel);
  const selected = await select(input, labels, {
    showDivider: false,
    backLabel: '모듈 선택으로 돌아가기',
    backPosition: 'top',
    redraw: () => {
      showTitle();
      stdout.write(`\n▶ ${scenario} 개별 시나리오 선택\n`);
      if (scenario === '02_nova') {
        stdout.write(
          `${color.yellow}※ 일부 시나리오는 앞선 시나리오에서 생성한 자원이 필요합니다.${color.reset}\n`,
        );
      }
      if (isIndividualOnlyModule(flow, scenario)) {
        stdout.write(
          `${color.yellow}※ 호스트에 영향을 주는 시나리오가 있어 일괄 실행 없이 하나씩 골라 실행합니다.${color.reset}\n`,
        );
      }
    },
  });

  if (selected === BACK) return BACK;
  return relative(rootDir, specs[labels.indexOf(selected)]).replaceAll('\\', '/');
}

async function selectIndividualScenario(
  input,
  scenarios,
  scenarioPath,
  flow,
  showTitle,
  rootDir,
) {
  while (true) {
    const scenario = await select(
      input,
      scenarios.filter(name => (
        containsContrabassSpec(resolve(scenarioPath, name))
      )),
      {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        redraw: () => {
          showTitle();
          stdout.write(`\n▶ ${flow.label} 개별 실행 모듈 선택\n`);
        },
      },
    );

    if (scenario === BACK) return BACK;

    const target = await selectSpecInModule(input, scenarioPath, scenario, showTitle, rootDir, flow);
    if (target === BACK) continue;
    return target;
  }
}

const MIGRATION_TARGET_AUTO_LABEL = 'CPU·메모리 사용량이 가장 낮은 호스트로 자동 이동';

/** 생성 전체, 02_nova 전체, INT-CON-045 개별 실행에 다중 마이그레이션(045)이 포함된다. */
function includesMultiMigration(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/02_nova'
    || /\/02_nova\/\d+_INT_CON_045\.spec\.ts$/.test(target)
  ));
}

/**
 * INT-CON-045 다중 마이그레이션의 이동 호스트를 고른다.
 * API로 조회한 사용 가능한 컴퓨트 호스트 중 하나를 고르거나, 자동(사용량 최저)을 고른다.
 * 결과는 PW_MIGRATION_TARGET_HOST로 전달하며, 비어 있으면 045가 사용량이 가장 낮은 호스트를 고른다.
 */
async function askMigrationTargetHost(input, showTitle, envValues) {
  showTitle();
  stdout.write('\n▶ INT-CON-045 다중 마이그레이션 이동 호스트 선택\n');
  stdout.write('\n 🔑 컴퓨트 호스트 목록을 조회합니다...\n');

  let hosts = [];
  try {
    const { listContrabassComputeHosts } = await import('./api-config.mjs');
    hosts = await listContrabassComputeHosts(envValues);
  } catch (error) {
    stdout.write(
      `\n${color.yellow}ℹ️ 호스트 목록을 조회하지 못해 자동 선택만 가능합니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
  }

  const choice = await select(
    input,
    [MIGRATION_TARGET_AUTO_LABEL, ...hosts],
    {
      showDivider: false,
      backLabel: '이전 메뉴로 돌아가기',
      backPosition: 'top',
      redraw: () => {
        showTitle();
        stdout.write('\n▶ INT-CON-045 다중 마이그레이션 이동 호스트 선택\n');
        stdout.write(`${color.yellow}※ VM이 생성된 출발 호스트는 이동 대상이 될 수 없습니다. 고른 호스트가 출발 호스트와 같으면 실패합니다.${color.reset}\n`);
      },
    },
  );
  if (choice === BACK) return BACK;
  return {
    PW_MIGRATION_TARGET_HOST: choice === MIGRATION_TARGET_AUTO_LABEL ? '' : choice,
  };
}

const SHARED_STORAGE_MIGRATION_LABEL = '공유 스토리지 환경 - 블록 마이그레이션 사용 안 함';
const LOCAL_DISK_MIGRATION_LABEL = '로컬 디스크 환경 - 블록 마이그레이션 사용';

/**
 * INT-CON-045 블록 마이그레이션 사용 여부를 묻는다.
 * 결과는 PW_MIGRATION_BLOCK('1' 사용 / '0' 미사용)으로 전달한다.
 */
async function askBlockMigration(input, showTitle) {
  const choice = await select(
    input,
    [SHARED_STORAGE_MIGRATION_LABEL, LOCAL_DISK_MIGRATION_LABEL],
    {
      showDivider: false,
      backLabel: '이전 메뉴로 돌아가기',
      backPosition: 'top',
      redraw: () => {
        showTitle();
        stdout.write('\n▶ INT-CON-045 다중 마이그레이션 방식 선택\n');
        stdout.write(`${color.yellow}※ 공유 스토리지(Ceph, NFS 등) 환경: 블록 마이그레이션 미사용\n`);
        stdout.write(`   호스트 로컬 디스크 환경: 블록 마이그레이션 사용${color.reset}\n`);
      },
    },
  );
  if (choice === BACK) return BACK;
  return { PW_MIGRATION_BLOCK: choice === LOCAL_DISK_MIGRATION_LABEL ? '1' : '0' };
}

/** 생성 전체, 08_management 전체, INT-CON-048 개별 실행에 유지보수 모드(048)가 포함된다. */
function includesMaintenance(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/08_management'
    || /\/08_management\/\d+_INT_CON_048\.spec\.ts$/.test(target)
  ));
}

const MAINTENANCE_BLOCK_CHOICES = [
  { label: '모두 블록 마이그레이션 체크', value: 'all' },
  { label: '모두 블록 마이그레이션 체크 안 함', value: 'none' },
  { label: 'VM별로 선택 (지금 VM마다 정함)', value: 'each' },
];

/**
 * 유지보수 호스트의 VM 목록을 조회해 VM마다 블록 마이그레이션 적용 여부를 미리 정한다.
 * 결과는 { VM 이름: true/false } 형태. 조회 실패·VM 없음이면 BACK.
 */
async function askBlockMigrationPerVm(input, envValues, hostName) {
  stdout.write(`\n 🔑 ${hostName}의 인스턴스 목록을 조회합니다...\n`);
  let servers = [];
  let scopeLabel = '';
  try {
    const { listContrabassServersOnHost } = await import('./api-config.mjs');
    const result = await listContrabassServersOnHost(envValues, hostName);
    servers = result.servers;
    scopeLabel = result.failedProjects.length === 0
      ? '전체 프로젝트'
      : `전체 프로젝트, 조회 실패: ${result.failedProjects.join(', ')}`;
  } catch (error) {
    stdout.write(`\n${color.red}❌ 인스턴스 목록을 조회하지 못했습니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`);
    await input.question('[Enter] 계속 진행');
    return BACK;
  }
  if (servers.length === 0) {
    stdout.write(`\n${color.yellow}ℹ️ ${hostName}에서 조회된 인스턴스가 없습니다. (${scopeLabel})${color.reset}\n`);
    await input.question('[Enter] 계속 진행');
    return BACK;
  }

  stdout.write(`\n▶ ${hostName} VM별 블록 마이그레이션 적용 여부 (${servers.length}개, ${scopeLabel})\n`);
  const stopped = servers.filter(server => server.status && server.status.toUpperCase() !== 'ACTIVE');
  if (stopped.length > 0) {
    stdout.write(`${color.yellow}※ ACTIVE가 아닌 VM은 마이그레이션에 실패할 수 있고, 실패하면 TC도 실패합니다: ${stopped.map(server => `${server.name}(${server.status})`).join(', ')}${color.reset}\n`);
  }
  const decisions = {};
  for (const server of servers) {
    const info = [server.status, server.tenantName].filter(Boolean).join(', ');
    while (true) {
      const answer = (await input.question(`  ${server.name}${info ? ` (${info})` : ''}  블록 마이그레이션 적용? [y/n] > `)).trim().toLowerCase();
      if (answer === 'y' || answer === 'n') {
        decisions[server.name] = answer === 'y';
        break;
      }
      stdout.write(`${color.red}  y 또는 n을 입력해 주세요.${color.reset}\n`);
    }
  }
  return decisions;
}

function printMaintenanceCaution() {
  stdout.write('\n▶ INT-CON-048 유지보수 모드\n');
  stdout.write(`${color.yellow}※ 주의 사항\n`);
  stdout.write('  - 선택한 호스트의 VM을 모두 이동 호스트로 마이그레이션하고, 호스트를 유지보수 모드(사용 중지)로 전환합니다.\n');
  stdout.write('  - 다른 사용자의 VM도 함께 이동됩니다. 공용 환경에서는 사용 중인 VM이 없는지 확인하세요.\n');
  stdout.write('  - 테스트 마지막에 유지보수 모드를 해제해 호스트를 원래대로 돌려놓습니다.\n');
  stdout.write(`  - "VM별로 선택"은 지금 VM마다 정합니다. 실행 시점에 새로 생긴 VM은 블록 마이그레이션 체크 안 함으로 처리합니다.${color.reset}\n`);
}

/**
 * INT-CON-048 유지보수 대상 호스트, 이동 호스트, 블록 마이그레이션 방식을 고른다.
 * 결과는 PW_MAINT_SOURCE_HOST, PW_MAINT_TARGET_HOST, PW_MAINT_BLOCK('all' | 'none' | 'each'),
 * PW_MAINT_BLOCK_VMS('each'일 때 { VM 이름: true/false } JSON)로 전달한다.
 */
async function askMaintenanceOptions(input, showTitle, envValues) {
  showTitle();
  printMaintenanceCaution();
  stdout.write('\n 🔑 컴퓨트 호스트 목록을 조회합니다...\n');

  let hosts = [];
  try {
    const { listContrabassComputeHostDetails } = await import('./api-config.mjs');
    hosts = await listContrabassComputeHostDetails(envValues);
  } catch (error) {
    stdout.write(
      `\n${color.red}❌ 호스트 목록을 조회하지 못해 유지보수 모드 테스트를 진행할 수 없습니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
    return BACK;
  }
  if (hosts.length < 2) {
    stdout.write(`\n${color.red}❌ 사용 가능한 호스트가 2개 이상이어야 합니다. 조회된 호스트: ${hosts.map(host => host.name).join(', ')}${color.reset}\n`);
    await input.question('[Enter] 계속 진행');
    return BACK;
  }

  const hostLabel = host => `${host.name}  (실행 중 VM ${host.runningVms ?? '?'}개)`;
  const redraw = step => () => {
    showTitle();
    printMaintenanceCaution();
    stdout.write(`\n${step}\n`);
  };

  while (true) {
    const sourceLabels = hosts.map(hostLabel);
    const source = await select(input, sourceLabels, {
      showDivider: false,
      backLabel: '이전 메뉴로 돌아가기',
      backPosition: 'top',
      redraw: redraw('[1/3] 유지보수 모드로 전환할 호스트 선택'),
    });
    if (source === BACK) return BACK;
    const sourceHost = hosts[sourceLabels.indexOf(source)];

    const targets = hosts.filter(host => host.name !== sourceHost.name);
    const targetLabels = targets.map(hostLabel);
    const target = await select(input, targetLabels, {
      showDivider: false,
      backLabel: '유지보수 호스트 선택으로 돌아가기',
      backPosition: 'top',
      redraw: redraw(`[2/3] VM을 옮길 이동 호스트 선택 (유지보수 호스트: ${sourceHost.name})`),
    });
    if (target === BACK) continue;
    const targetHost = targets[targetLabels.indexOf(target)];

    const blockLabels = MAINTENANCE_BLOCK_CHOICES.map(choice => choice.label);
    const block = await select(input, blockLabels, {
      showDivider: false,
      backLabel: '유지보수 호스트 선택으로 돌아가기',
      backPosition: 'top',
      redraw: redraw(`[3/3] "마이그레이션 가능" VM의 블록 마이그레이션 설정 (${sourceHost.name} → ${targetHost.name})`),
    });
    if (block === BACK) continue;
    const blockMode = MAINTENANCE_BLOCK_CHOICES[blockLabels.indexOf(block)].value;

    let perVm = {};
    if (blockMode === 'each') {
      const decisions = await askBlockMigrationPerVm(input, envValues, sourceHost.name);
      if (decisions === BACK) continue;
      perVm = decisions;
    }

    return {
      PW_MAINT_SOURCE_HOST: sourceHost.name,
      PW_MAINT_TARGET_HOST: targetHost.name,
      PW_MAINT_BLOCK: blockMode,
      PW_MAINT_BLOCK_VMS: blockMode === 'each' ? JSON.stringify(perVm) : '',
    };
  }
}

const FIRST_HOST_GROUP_LABEL = '호스트 그룹 목록의 첫 번째 항목';

/** 생성 전체, 08_management 전체, INT-CON-049 개별 실행에 최적배치(049)가 포함된다. */
function includesOptimalPlacement(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/08_management'
    || /\/08_management\/\d+_INT_CON_049\.spec\.ts$/.test(target)
  ));
}

/**
 * INT-CON-049에서 최적배치를 조회할 호스트 그룹을 고른다. 결과는 PW_HOST_GROUP으로 전달하며,
 * 비어 있으면 049가 호스트 그룹 목록의 첫 번째 항목을 연다.
 */
async function askHostGroup(input, showTitle, envValues) {
  const printNotice = () => {
    stdout.write('\n▶ INT-CON-049 최적배치 호스트 그룹 선택\n');
    stdout.write(`${color.yellow}※ 주의 사항\n`);
    stdout.write('  - 호스트 그룹이 미리 만들어져 있어야 합니다. (관리 > 호스트 그룹)\n');
    stdout.write(`  - 최적 배치 조회 결과 화면 캡처까지만 진행합니다. 최적배치를 실행(VM 재배치)하지 않습니다.${color.reset}\n`);
  };
  showTitle();
  printNotice();
  stdout.write('\n 🔑 호스트 그룹 목록을 조회합니다...\n');

  let groups = [];
  try {
    const { listContrabassHostGroups } = await import('./api-config.mjs');
    groups = await listContrabassHostGroups(envValues);
  } catch (error) {
    stdout.write(
      `\n${color.yellow}ℹ️ 호스트 그룹 목록을 조회하지 못해 첫 번째 항목만 선택 가능합니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
  }

  const labels = groups.map(group => `${group.name}  (호스트 ${group.hosts.length}개: ${group.hosts.join(', ')})`);
  const choice = await select(input, [FIRST_HOST_GROUP_LABEL, ...labels], {
    showDivider: false,
    backLabel: '이전 메뉴로 돌아가기',
    backPosition: 'top',
    redraw: () => {
      showTitle();
      printNotice();
    },
  });
  if (choice === BACK) return BACK;
  return { PW_HOST_GROUP: choice === FIRST_HOST_GROUP_LABEL ? '' : groups[labels.indexOf(choice)].name };
}

const MASAKARI_FIRST_SEGMENT_LABEL = 'HA 설정 목록의 첫 번째 항목';

/** 생성 전체, 09_masakari 전체, INT-CON-054 개별 실행에 HA 화면 확인(054)이 포함된다. */
function includesMasakari(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/09_masakari'
    || /\/09_masakari\/\d+_INT_CON_054\.spec\.ts$/.test(target)
  ));
}

/**
 * INT-CON-054에서 확인할 HA 설정을 고른다. 결과는 PW_MASAKARI_SEGMENT로 전달하며,
 * 비어 있으면 054가 HA 설정 목록의 첫 번째 항목을 연다.
 */
async function askMasakariSegment(input, showTitle, envValues) {
  const printNotice = () => {
    stdout.write('\n▶ INT-CON-054 HA 설정 선택\n');
    stdout.write(`${color.yellow}※ 09_masakari는 HA 설정·HA 호스트 화면을 캡처만 합니다. 자원을 생성하거나 변경하지 않습니다.${color.reset}\n`);
  };
  showTitle();
  printNotice();
  stdout.write('\n 🔑 HA 설정 목록을 조회합니다...\n');

  let segments = [];
  try {
    const { listContrabassMasakariSegments } = await import('./api-config.mjs');
    segments = await listContrabassMasakariSegments(envValues);
  } catch (error) {
    stdout.write(
      `\n${color.yellow}ℹ️ HA 설정 목록을 조회하지 못해 첫 번째 항목만 선택 가능합니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
  }

  const choice = await select(input, [MASAKARI_FIRST_SEGMENT_LABEL, ...segments], {
    showDivider: false,
    backLabel: '이전 메뉴로 돌아가기',
    backPosition: 'top',
    redraw: () => {
      showTitle();
      printNotice();
    },
  });
  if (choice === BACK) return BACK;
  return { PW_MASAKARI_SEGMENT: choice === MASAKARI_FIRST_SEGMENT_LABEL ? '' : choice };
}

function runTargets(targets) {
  return targets.map(target => ({
    target,
    runnerOptions: contrabassRunnerOptions(target),
  }));
}

export async function selectContrabassRequest({
  input,
  env,
  rootDir,
  showTitle,
}) {
  const productPath = resolve(rootDir, 'product', 'contrabass');
  showTitle();
  const action = await selectAction(input);

  if (action === BACK) return { kind: 'back' };
  if (action === CONTRABASS_RESOURCE_INFO_LABEL) {
    await showContrabassResourceInfo(input, showTitle, rootDir);
    return { kind: 'continue' };
  }
  if (action === CONTRABASS_IMAGE_UPLOAD_LABEL) {
    const uploadValues = await promptContrabassImageUpload(
      input,
      showTitle,
      {
        rootDir,
        projectName: env.values.TEST_PROJECT_NAME,
      },
    );
    if (uploadValues === BACK) return { kind: 'continue' };
    if (uploadValues === QUIT) return { kind: 'quit' };

    const target = 'product/contrabass/create/01_preconditions/10_INT_CON_004.spec.ts';
    return {
      kind: 'run',
      targets: runTargets([target]),
      values: {
        ...env.values,
        ...uploadValues,
      },
      logScenario: '이미지 업로드',
      notice: '이미지 업로드가 ACTIVE가 될 때까지 브라우저 페이지를 조작하지 마세요.',
      successMessage: '이미지 업로드 성공',
      failureMessage: '이미지 업로드 실패',
      afterSuccess: 'chooseUploadedImage',
    };
  }

  const flow = action;
  const scenarioPath = resolve(productPath, flow.directory);
  const targetRoot = `product/contrabass/${flow.directory}`;
  const scenarios = contrabassScenarioDirectories(scenarioPath);

  while (true) {
    const scenario = await select(input, scenarios, {
      showDivider: false,
      backLabel: '이전 메뉴로 돌아가기',
      backPosition: 'top',
      letterChoices: [
        {
          key: 'a',
          label: '전체 시나리오 실행',
          value: '전체',
        },
        {
          key: 's',
          label: CONTRABASS_INDIVIDUAL_SCENARIO_LABEL,
        },
      ],
      redraw: () => {
        showTitle();
        stdout.write(`\n▶ ${flow.label} 시나리오 선택\n`);
        if (flow.directory === 'create') {
          stdout.write(
            `${color.yellow}※ ${INDIVIDUAL_ONLY_CREATE_MODULES.join(', ')}은(는) 호스트에 영향을 주는 시나리오라 전체 실행에서 빠지고, 고르면 개별 시나리오 선택으로 넘어갑니다.${color.reset}\n`,
          );
        }
      },
    });

    if (scenario === BACK) return { kind: 'continue' };

    let individualTarget;
    if (scenario === CONTRABASS_INDIVIDUAL_SCENARIO_LABEL) {
      individualTarget = await selectIndividualScenario(
        input,
        scenarios,
        scenarioPath,
        flow,
        showTitle,
        rootDir,
      );
      if (individualTarget === BACK) continue;
    } else if (isIndividualOnlyModule(flow, scenario)) {
      // 일괄 실행하지 않는 모듈은 고르면 바로 그 모듈의 개별 시나리오 선택으로 넘어간다.
      individualTarget = await selectSpecInModule(input, scenarioPath, scenario, showTitle, rootDir, flow);
      if (individualTarget === BACK) continue;
    }

    if (
      !individualTarget
      && scenario !== '전체'
      && !containsContrabassSpec(resolve(scenarioPath, scenario))
    ) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('[Enter] 계속 진행');
      continue;
    }

    const runnableModules = [...scenarios]
      .filter(name => containsContrabassSpec(resolve(scenarioPath, name)));
    const targets = individualTarget
      ? [individualTarget]
      : scenario === '전체' && flow.directory === 'delete'
        ? runnableModules.reverse().map(name => `${targetRoot}/${name}`)
        : scenario === '전체'
          // 생성 전체 실행은 개별 실행 전용 모듈(08_management)을 빼고 모듈 순서대로 실행한다.
          ? runnableModules
            .filter(name => !isIndividualOnlyModule(flow, name))
            .map(name => `${targetRoot}/${name}`)
          : [`${targetRoot}/${scenario}`];

    let migrationValues = {};
    if (includesMultiMigration(targets)) {
      const hostAnswer = await askMigrationTargetHost(input, showTitle, env.values);
      if (hostAnswer === BACK) continue;
      const blockAnswer = await askBlockMigration(input, showTitle);
      if (blockAnswer === BACK) continue;
      migrationValues = { ...hostAnswer, ...blockAnswer };
    }

    let maintenanceValues = {};
    if (includesMaintenance(targets)) {
      const maintenanceAnswer = await askMaintenanceOptions(input, showTitle, env.values);
      if (maintenanceAnswer === BACK) continue;
      maintenanceValues = maintenanceAnswer;
    }

    let hostGroupValues = {};
    if (includesOptimalPlacement(targets)) {
      const hostGroupAnswer = await askHostGroup(input, showTitle, env.values);
      if (hostGroupAnswer === BACK) continue;
      hostGroupValues = hostGroupAnswer;
    }

    let masakariValues = {};
    if (includesMasakari(targets)) {
      const segmentAnswer = await askMasakariSegment(input, showTitle, env.values);
      if (segmentAnswer === BACK) continue;
      masakariValues = segmentAnswer;
    }

    const notices = [
      includesMultiMigration(targets)
        ? `INT-CON-045 이동 호스트: ${migrationValues.PW_MIGRATION_TARGET_HOST || '사용량이 가장 낮은 호스트 자동 선택'}`
          + ` / 블록 마이그레이션: ${migrationValues.PW_MIGRATION_BLOCK === '1' ? '사용' : '사용 안 함'}`
        : '',
      includesMaintenance(targets)
        ? `INT-CON-048 유지보수 모드: ${maintenanceValues.PW_MAINT_SOURCE_HOST} → ${maintenanceValues.PW_MAINT_TARGET_HOST}`
          + ` / 블록 마이그레이션: ${MAINTENANCE_BLOCK_CHOICES.find(choice => choice.value === maintenanceValues.PW_MAINT_BLOCK)?.label}`
        : '',
      includesOptimalPlacement(targets)
        ? `INT-CON-049 최적배치 호스트 그룹: ${hostGroupValues.PW_HOST_GROUP || FIRST_HOST_GROUP_LABEL} (조회까지만 진행)`
        : '',
      includesMasakari(targets)
        ? `INT-CON-054 HA 설정: ${masakariValues.PW_MASAKARI_SEGMENT || MASAKARI_FIRST_SEGMENT_LABEL} (화면 캡처만 진행)`
        : '',
    ].filter(Boolean);

    return {
      kind: 'run',
      targets: runTargets(targets),
      values: {
        ...env.values,
        ...(individualTarget ? { PW_INDIVIDUAL_SCENARIO: '1' } : {}),
        ...migrationValues,
        ...maintenanceValues,
        ...hostGroupValues,
        ...masakariValues,
      },
      ...(notices.length > 0 ? { notice: notices.join('\n') } : {}),
      successMessage: '시나리오 수행 성공',
      failureMessage: '시나리오 수행 실패',
    };
  }
}

export async function completeContrabassRequest({
  request,
  passed,
  input,
  showTitle,
  rootDir,
}) {
  if (passed && request.afterSuccess === 'chooseUploadedImage') {
    await chooseContrabassUploadedImage(input, showTitle, rootDir);
  }
}

async function configureEnvironment(...args) {
  const { configureContrabassFromApi } = await import('./api-config.mjs');
  return configureContrabassFromApi(...args);
}

export const contrabassLauncher = {
  environmentBackLabel: '이전 메뉴로 돌아가기',
  configureEnvironment,
  selectRequest: selectContrabassRequest,
  completeRequest: completeContrabassRequest,
};
