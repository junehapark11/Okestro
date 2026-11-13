import {
  existsSync,
} from 'node:fs';
import {
  relative,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  formatTestExecutionDisplay,
  TEST_EXECUTION_LABEL,
} from '../../../common/env/execution-network.mjs';
import {
  BACK,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  CONTRABASS_FLOWS,
  CONTRABASS_IMAGE_DELETE_LABEL,
  CONTRABASS_IMAGE_DELETE_SPEC,
  CONTRABASS_IMAGE_MENU_LABEL,
  CONTRABASS_IMAGE_UPLOAD_LABEL,
  CONTRABASS_HIDDEN_INDIVIDUAL_SPECS,
  CONTRABASS_INDIVIDUAL_ONLY_CREATE_MODULES,
  CONTRABASS_INDIVIDUAL_SCENARIO_LABEL,
  CONTRABASS_RESOURCE_CLEANUP_LABEL,
  CONTRABASS_RESOURCE_INFO_LABEL,
  CONTRABASS_SCENARIO_ORDER,
  containsContrabassSpec,
  contrabassRunnerOptions,
  contrabassModuleLabel,
  contrabassScenarioDirectories,
  contrabassSpecFiles,
  contrabassSpecLabel,
} from './config.mjs';
import {
  promptContrabassImageDelete,
} from './image-delete.mjs';
import {
  promptContrabassImageUpload,
} from './image-upload.mjs';
import {
  promptContrabassResourceCleanup,
} from './resource-cleanup.mjs';
import {
  latestDeleteSection,
  sectionRunValues,
} from './ids-sections.mjs';
import {
  configureNovaMigration,
  consumeOneTimeNovaMigration,
  effectiveNovaMigrationValues,
  includesLiveMigration,
  isNovaMigrationConfigured,
  includesMultiMigration,
  NOVA_MIGRATION_SETTING_LABEL,
  novaMigrationSummary,
  printNovaMigrationSettings,
} from './migration-config.mjs';
import {
  BARBICAN_SSL_SETTING_LABEL,
  configureBarbicanSsl,
  consumeOneTimeBarbicanSsl,
  effectiveBarbicanSslValues,
  includesBarbican,
  isBarbicanSslConfigured,
  printBarbicanSslSettings,
} from './barbican-config.mjs';
import {
  CLONE_SETTING_LABEL,
  cloneConsistentSnapshotLabel,
  configureClone,
  consumeOneTimeClone,
  effectiveCloneValues,
  includesClone,
  printCloneSettings,
} from './clone-config.mjs';
import {
  chooseContrabassUploadedImage,
  currentContrabassTestImage,
  migrateLegacyActiveImage,
  readUploadedActiveImage,
  refreshTestImage,
  showContrabassResourceInfo,
} from './resource-info.mjs';

/*
 * 생성 흐름에서 일괄 실행하지 않고 개별 시나리오로만 실행하는 모듈.
 * 08_management는 유지보수 모드 등 호스트에 영향을 주는 시나리오라 하나씩 골라 실행한다.
 */
function isIndividualOnlyModule(flow, scenario) {
  return flow.directory === 'create'
    && CONTRABASS_INDIVIDUAL_ONLY_CREATE_MODULES.includes(scenario);
}

/** 모듈 안의 시나리오 하나를 고른다. 반환: 실행할 spec 경로 또는 BACK. */
async function selectSpecInModule(input, scenarioPath, scenario, showTitle, rootDir, flow) {
  const specs = contrabassSpecFiles(resolve(scenarioPath, scenario))
    .filter(spec => !CONTRABASS_HIDDEN_INDIVIDUAL_SPECS.some(pattern => pattern.test(spec)));
  if (specs.length === 0) {
    stdout.write(
      `\n${color.yellow}ℹ️ ${contrabassModuleLabel(scenario)}에 개별 실행할 시나리오가 없습니다.${color.reset}\n\n`,
    );
    await input.question('[Enter] 계속 진행');
    return BACK;
  }
  // 고를 시나리오가 하나뿐이면(삭제 모듈 대부분) 선택 화면 없이 바로 그 시나리오로 진행한다.
  if (specs.length === 1) {
    return relative(rootDir, specs[0]).replaceAll('\\', '/');
  }

  const labels = specs.map(contrabassSpecLabel);
  const selected = await select(input, labels, {
    showDivider: false,
    backLabel: '모듈 선택으로 돌아가기',
    backPosition: 'top',
    redraw: () => {
      showTitle();
      stdout.write(`\n▶ ${contrabassModuleLabel(scenario)} 개별 시나리오 선택\n`);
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

/**
 * 생성·삭제 중 하나를 고른다. 02_nova·08_management는 마이그레이션 관련 설정(028·047)도 여기서 고친다.
 * 반환: CONTRABASS_FLOWS 항목 또는 BACK.
 */
/*
 * 모듈별 사전 설정. 해당 모듈의 생성/삭제 화면에 설정 메뉴가 붙고,
 * 설정이 안 돼 있으면 그 모듈 생성(전체 생성 포함)을 막는다.
 */
const MODULE_SETTINGS = {
  // 마이그레이션 설정(028·047 공용)은 02_nova·08_management 어디서 해도 같은 값(.env)을 쓴다.
  '02_nova': {
    label: NOVA_MIGRATION_SETTING_LABEL,
    print: printNovaMigrationSettings,
    configure: configureNovaMigration,
    isConfigured: values => isNovaMigrationConfigured(effectiveNovaMigrationValues(values)),
    missingMessage: 'Nova 생성(INT-CON-028)에는 마이그레이션 관련 설정이 먼저 필요합니다.',
  },
  // 08_management는 047을 고를 때만 확인한다(다른 Management 시나리오는 설정 없이 실행).
  '08_management': {
    label: NOVA_MIGRATION_SETTING_LABEL,
    print: printNovaMigrationSettings,
    configure: configureNovaMigration,
    isConfigured: values => isNovaMigrationConfigured(effectiveNovaMigrationValues(values)),
    missingMessage: 'INT-CON-047 다중 마이그레이션에는 마이그레이션 관련 설정이 먼저 필요합니다.',
    requiredFor: target => includesMultiMigration([target]),
  },
  '06_barbican': {
    label: BARBICAN_SSL_SETTING_LABEL,
    print: printBarbicanSslSettings,
    configure: configureBarbicanSsl,
    isConfigured: values => isBarbicanSslConfigured(effectiveBarbicanSslValues(values)),
    missingMessage: 'Barbican 생성에는 SSL 관련 설정(SSL 인증서 경로)이 먼저 필요합니다.',
  },
};

/*
 * 생성을 막지 않는 추가 설정. 미설정이면 기본값으로 실행한다.
 * 02_nova 복제(024): 일관성 보장 스냅샷 허용(기본 ON).
 */
const MODULE_OPTIONAL_SETTINGS = {
  '02_nova': [
    {
      label: CLONE_SETTING_LABEL,
      print: printCloneSettings,
      configure: configureClone,
    },
  ],
};

/** 전체 생성에서 확인할 모듈 설정: 생성 시나리오가 실제로 있는 모듈만. */
function wholeCreateSettings(productPath) {
  return Object.keys(MODULE_SETTINGS).filter(name => (
    !isIndividualOnlyModule({ directory: 'create' }, name)
    && hasSpecs(resolve(productPath, 'create', name))
  ));
}

/**
 * 생성·삭제 중 하나를 고른다. 02_nova·08_management(마이그레이션)·06_barbican(SSL)은 사전 설정도 여기서 고친다.
 * 반환: CONTRABASS_FLOWS 항목 또는 BACK.
 */
async function selectFlow(input, showTitle, title, { env, rootDir } = {}) {
  const labels = CONTRABASS_FLOWS.map(flow => flow.label);
  const settings = env ? MODULE_SETTINGS[title] : undefined;
  const menuSettings = env
    ? [...(settings ? [settings] : []), ...(MODULE_OPTIONAL_SETTINGS[title] ?? [])]
    : [];
  while (true) {
    const choice = await select(input, [...labels, ...menuSettings.map(item => item.label)], {
      showDivider: false,
      backLabel: '시나리오 선택으로 돌아가기',
      backPosition: 'top',
      spacerAfterIndexes: menuSettings.length > 0 ? [labels.length - 1] : [],
      redraw: () => {
        showTitle();
        stdout.write(`\n▶ ${contrabassModuleLabel(title)} - 생성/삭제 선택\n`);
        for (const item of menuSettings) item.print(env.values);
      },
    });
    if (choice === BACK) return BACK;
    const chosenSetting = menuSettings.find(item => item.label === choice);
    if (chosenSetting) {
      await chosenSetting.configure(input, showTitle, env, rootDir);
      continue;
    }
    const flow = CONTRABASS_FLOWS[labels.indexOf(choice)];
    if (flow.directory === 'create' && env) {
      const required = title === '전체 시나리오'
        ? wholeCreateSettings(resolve(rootDir, 'product', 'contrabass'))
        // requiredFor가 있는 모듈은 시나리오를 고른 뒤에 확인한다(missingTargetSettings).
        : settings && !settings.requiredFor ? [title] : [];
      if (await warnMissingSettings(input, required, env.values)) continue;
    }
    return flow;
  }
}

/** 설정이 안 된 모듈이 있으면 안내하고 true. */
async function warnMissingSettings(input, names, values) {
  const missing = names.filter(name => !MODULE_SETTINGS[name].isConfigured(values));
  if (missing.length === 0) return false;
  stdout.write(`\n${color.red}❌ 생성 전에 필요한 설정이 되어 있지 않습니다.${color.reset}\n`);
  for (const name of missing) {
    stdout.write(
      `${color.yellow}   - ${MODULE_SETTINGS[name].missingMessage}\n`
      + `     시나리오 선택 > ${contrabassModuleLabel(name)} > ${MODULE_SETTINGS[name].label}에서 먼저 설정해 주세요.${color.reset}\n`,
    );
  }
  stdout.write('\n');
  await input.question('[Enter] 뒤로 가기');
  return true;
}

/** 개별 시나리오 단위로 필요한 설정(requiredFor)이 있는 모듈 이름 목록. 예: 08_management의 047. */
function missingTargetSettings(flow, scenario, target) {
  const settings = MODULE_SETTINGS[scenario];
  return flow.directory === 'create' && settings?.requiredFor?.(target) ? [scenario] : [];
}

/** 생성·삭제 폴더의 모듈 목록(모듈 순서 유지). 시나리오가 아직 없는 모듈(06_barbican 등)도 보여 준다. */
function contrabassModules(productPath) {
  const modules = [];
  for (const flow of CONTRABASS_FLOWS) {
    const flowPath = resolve(productPath, flow.directory);
    for (const name of contrabassScenarioDirectories(flowPath)) {
      if (!modules.includes(name)) modules.push(name);
    }
  }
  const order = name => {
    const index = CONTRABASS_SCENARIO_ORDER.indexOf(name);
    return index < 0 ? CONTRABASS_SCENARIO_ORDER.length : index;
  };
  return modules.sort((a, b) => order(a) - order(b) || a.localeCompare(b));
}

function hasSpecs(directory) {
  return existsSync(directory) && containsContrabassSpec(directory);
}

/** INT-CON-048 개별 실행에 유지보수 모드(048)가 포함된다. 08_management는 개별 실행 전용이라 생성 전체·모듈 전체 실행에는 없다. */
function includesMaintenance(targets) {
  return targets.some(target => (
    /\/08_management\/\d+_INT-CON-048\.spec\.ts$/.test(target)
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

/** INT-CON-063(최적 배치 가용 호스트 필터링) 개별 실행이 포함된다. */
function includesHostFilter(targets) {
  return targets.some(target => (
    /\/08_management\/\d+_INT-CON-063\.spec\.ts$/.test(target)
  ));
}

/**
 * INT-CON-063에서 비활성화할 호스트를 고른다. ENABLED·UP 호스트 중 호스트 그룹에 속한 것만 보여 준다.
 * 결과는 PW_DISABLE_HOST, PW_DISABLE_HOST_GROUP으로 전달한다.
 */
async function askDisableHost(input, showTitle, envValues) {
  const printNotice = () => {
    stdout.write('\n▶ INT-CON-063 비활성화할 호스트 선택\n');
    stdout.write(`${color.yellow}※ 주의 사항\n`);
    stdout.write('  - 호스트 그룹이 미리 만들어져 있고, 비활성화할 호스트가 그 그룹에 들어 있어야 합니다. (관리 > 호스트 그룹)\n');
    stdout.write('  - 그룹 생성·호스트 추가는 자동으로 하지 않습니다. 그룹에 속한 ENABLED·UP 호스트만 아래 목록에 나옵니다.\n');
    stdout.write('  - 선택한 호스트의 이용 상태를 DISABLED로 바꾼 뒤, 그 호스트 그룹의 최적 배치 화면에서 제외됐는지 확인합니다.\n');
    stdout.write('  - 비활성화된 동안 그 호스트에는 새 VM이 배치되지 않습니다. 공용 환경이면 다른 사용자에게 알리세요.\n');
    stdout.write(`  - 테스트 마지막에 성공·실패와 관계없이 호스트를 다시 ENABLED로 돌려놓습니다.${color.reset}\n`);
  };
  showTitle();
  printNotice();
  stdout.write('\n 🔑 호스트와 호스트 그룹 목록을 조회합니다...\n');

  let candidates = [];
  try {
    const { listContrabassComputeHostDetails, listContrabassHostGroups } = await import('./api-config.mjs');
    const hosts = await listContrabassComputeHostDetails(envValues);
    const groups = await listContrabassHostGroups(envValues);
    candidates = hosts.flatMap(host => {
      const group = groups.find(item => item.hosts.includes(host.name));
      return group ? [{ ...host, group: group.name }] : [];
    });
  } catch (error) {
    stdout.write(
      `\n${color.red}❌ 호스트 목록을 조회하지 못해 INT-CON-063을 진행할 수 없습니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
    return BACK;
  }
  if (candidates.length === 0) {
    stdout.write(`\n${color.red}❌ 호스트 그룹에 속한 ENABLED·UP 호스트가 없습니다.${color.reset}\n`);
    stdout.write('   관리 > 호스트 그룹에서 그룹을 만들고 ENABLED·UP 호스트를 추가한 뒤 다시 실행하세요.\n');
    stdout.write('   (최적 배치 화면에서 제외되는지 비교하려면 그룹에 호스트가 2개 이상 있는 것이 좋습니다.)\n');
    await input.question('[Enter] 계속 진행');
    return BACK;
  }

  const labels = candidates.map(host => `${host.name}  (그룹 ${host.group}, 실행 중 VM ${host.runningVms ?? '?'}개)`);
  const choice = await select(input, labels, {
    showDivider: false,
    backLabel: '이전 메뉴로 돌아가기',
    backPosition: 'top',
    redraw: () => {
      showTitle();
      printNotice();
    },
  });
  if (choice === BACK) return BACK;
  const host = candidates[labels.indexOf(choice)];
  return { PW_DISABLE_HOST: host.name, PW_DISABLE_HOST_GROUP: host.group };
}

const FIRST_HOST_GROUP_LABEL = '호스트 그룹 목록의 첫 번째 항목';

/** INT-CON-049 개별 실행에 최적배치(049)가 포함된다. 08_management는 개별 실행 전용이라 생성 전체·모듈 전체 실행에는 없다. */
function includesOptimalPlacement(targets) {
  return targets.some(target => (
    /\/08_management\/\d+_INT-CON-049\.spec\.ts$/.test(target)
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
    || /\/09_masakari\/\d+_INT-CON-054\.spec\.ts$/.test(target)
  ));
}

/**
 * INT-CON-054에서 확인할 HA 설정을 고른다. 결과는 PW_MASAKARI_SEGMENT로 전달하며,
 * 비어 있으면 054가 HA 설정 목록의 첫 번째 항목을 연다.
 */
async function askMasakariSegment(input, showTitle, envValues) {
  const printNotice = () => {
    stdout.write('\n▶ INT-CON-054 HA 설정 선택\n');
    stdout.write(`${color.yellow}※ Masakari는 HA 설정·HA 호스트 화면을 캡처만 합니다. 자원을 생성하거나 변경하지 않습니다.${color.reset}\n`);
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
  const modules = contrabassModules(productPath);
  // 테스트 이미지는 .env IMAGE_NAME 하나로 관리한다. 예전 ids.env 선택값은 옮기고, 파일 값으로 다시 맞춘다.
  const migratedImage = migrateLegacyActiveImage(rootDir, env);
  refreshTestImage(rootDir, env);

  while (true) {
    const choice = await select(input, modules, {
      formatChoice: contrabassModuleLabel,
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
        {
          key: 'r',
          label: CONTRABASS_RESOURCE_INFO_LABEL,
          spacerBefore: true,
        },
        {
          key: 'u',
          label: CONTRABASS_IMAGE_MENU_LABEL,
        },
        {
          key: 'c',
          label: CONTRABASS_RESOURCE_CLEANUP_LABEL,
        },
      ],
      redraw: () => {
        showTitle();
        stdout.write('\n▶ CONTRABASS 시나리오 선택\n\n');
        stdout.write(
          `  ${color.dim}${TEST_EXECUTION_LABEL}:${color.reset} `
          + `${formatTestExecutionDisplay(env.values)}\n`,
        );
        stdout.write(
          `  ${color.dim}검증 이미지:${color.reset} `
          + `${color.magenta}${currentContrabassTestImage(env.values) || '(미설정)'}${color.reset}\n`,
        );
        if (migratedImage) {
          stdout.write(`${color.dim}   (ids.env에 남아 있던 업로드 이미지 선택값을 .env IMAGE_NAME으로 옮겼습니다)${color.reset}\n`);
        }
      },
    });

    if (choice === BACK) return { kind: 'back' };
    if (choice === CONTRABASS_RESOURCE_INFO_LABEL) {
      await showContrabassResourceInfo(input, showTitle, rootDir);
      continue;
    }
    if (choice === CONTRABASS_RESOURCE_CLEANUP_LABEL) {
      await promptContrabassResourceCleanup(input, showTitle, env, rootDir, CONTRABASS_RESOURCE_CLEANUP_LABEL);
      continue;
    }
    if (choice === CONTRABASS_IMAGE_MENU_LABEL) {
      // 이미지는 여러 실행에 걸쳐 재활용하므로 업로드와 삭제를 이 메뉴에서 함께 다룬다.
      // 업로드 첫 화면에서 뒤로 가면 이 하위 메뉴로 돌아온다.
      let uploadValues;
      while (true) {
        const action = await select(input, [CONTRABASS_IMAGE_UPLOAD_LABEL, CONTRABASS_IMAGE_DELETE_LABEL], {
          showDivider: false,
          backLabel: '이전 메뉴로 돌아가기',
          backPosition: 'top',
          redraw: () => {
            showTitle();
            stdout.write(`\n▶ ${CONTRABASS_IMAGE_MENU_LABEL}\n`);
          },
        });
        if (action === BACK) break;
        if (action === CONTRABASS_IMAGE_DELETE_LABEL) {
          if (await promptContrabassImageDelete(input, showTitle, env, rootDir) === BACK) continue;
          // 삭제는 Playwright spec이 ids.env의 업로드 이미지를 이미지 목록 화면에서 지운다.
          return {
            kind: 'run',
            targets: runTargets([CONTRABASS_IMAGE_DELETE_SPEC]),
            values: { ...env.values },
            logScenario: '이미지 삭제',
            notice: '이미지 삭제가 끝날 때까지 브라우저 페이지를 조작하지 마세요.',
            successMessage: '이미지 삭제 성공',
            failureMessage: '이미지 삭제 실패',
            skipExecutionNetworkPrompt: true,
          };
        }
        uploadValues = await promptContrabassImageUpload(
          input,
          showTitle,
          {
            rootDir,
            projectName: env.values.PROJECT_NAME,
          },
        );
        if (uploadValues !== BACK) break;
      }
      if (uploadValues === undefined || uploadValues === BACK) continue;

      const target = 'product/contrabass/create/01_preconditions/10_INT-CON-004.spec.ts';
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
        afterRun: 'chooseUploadedImage',
        // 실행 뒤 이 값과 달라졌으면 이번 실행에서 004가 ACTIVE까지 확인한 것이다.
        uploadedImageBefore: readUploadedActiveImage(rootDir),
        skipExecutionNetworkPrompt: true,
      };
    }

    // 개별 실행은 모듈 → 생성/삭제 → 시나리오 순서로 고른다.
    let scenario = choice;
    if (choice === CONTRABASS_INDIVIDUAL_SCENARIO_LABEL) {
      scenario = await select(input, modules, {
      formatChoice: contrabassModuleLabel,
        showDivider: false,
        backLabel: '시나리오 선택으로 돌아가기',
        backPosition: 'top',
        redraw: () => {
          showTitle();
          stdout.write('\n▶ 개별 실행 모듈 선택\n');
        },
      });
      if (scenario === BACK) continue;
    }

    const flow = await selectFlow(input, showTitle, scenario === '전체' ? '전체 시나리오' : scenario, { env, rootDir });
    if (flow === BACK) continue;
    const scenarioPath = resolve(productPath, flow.directory);
    const targetRoot = `product/contrabass/${flow.directory}`;
    const scenarios = contrabassScenarioDirectories(scenarioPath);

    let individualTarget;
    if (choice === CONTRABASS_INDIVIDUAL_SCENARIO_LABEL || isIndividualOnlyModule(flow, scenario)) {
      if (!hasSpecs(resolve(scenarioPath, scenario))) {
        stdout.write(
          `\n${color.yellow}ℹ️ ${contrabassModuleLabel(scenario)}에 ${flow.label} 시나리오가 없습니다.${color.reset}\n\n`,
        );
        await input.question('[Enter] 계속 진행');
        continue;
      }
      individualTarget = await selectSpecInModule(input, scenarioPath, scenario, showTitle, rootDir, flow);
      if (individualTarget === BACK) continue;
      if (await warnMissingSettings(input, missingTargetSettings(flow, scenario, individualTarget), env.values)) continue;
    }

    if (
      !individualTarget
      && scenario !== '전체'
      && !hasSpecs(resolve(scenarioPath, scenario))
    ) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${contrabassModuleLabel(scenario)}에 ${flow.label} 시나리오가 없습니다.${color.reset}\n\n`,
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

    // 모듈 삭제(전체 삭제 제외)는 그 모듈 자원이 기록된 가장 최근 회차를 자동으로 골라 그 회차 자원만 지운다(launcher/ids-sections.mjs).
    const deleteSection = flow.directory === 'delete' && scenario !== '전체'
      ? latestDeleteSection(rootDir, scenario)
      : undefined;

    // 마이그레이션 설정(028·047)은 02_nova 또는 08_management > 마이그레이션 관련 설정에서 .env에 저장한 값을 쓴다.
    const migration = novaMigrationSummary(effectiveNovaMigrationValues(env.values));
    // "이번 실행에만 사용"으로 고른 값은 028·047이 들어간 이번 실행에 넘기고, 실행이 끝나면 비운다(completeContrabassRequest).
    const usesMigration = includesLiveMigration(targets) || includesMultiMigration(targets);
    const oneTimeMigrationValues = usesMigration
      ? effectiveNovaMigrationValues({})
      : {};
    // 06_barbican SSL 설정도 같은 방식(이번 실행에만 사용이면 이번 실행에 넘기고 실행 후 비움).
    const usesBarbican = includesBarbican(targets);
    const oneTimeSslValues = usesBarbican
      ? effectiveBarbicanSslValues({})
      : {};

    // 024 복제 설정(일관성 보장 스냅샷)도 같은 방식.
    const usesClone = flow.directory === 'create' && includesClone(targets);
    const oneTimeCloneValues = usesClone
      ? effectiveCloneValues({})
      : {};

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

    let disableHostValues = {};
    if (includesHostFilter(targets)) {
      const disableHostAnswer = await askDisableHost(input, showTitle, env.values);
      if (disableHostAnswer === BACK) continue;
      disableHostValues = disableHostAnswer;
    }

    let masakariValues = {};
    if (includesMasakari(targets)) {
      const segmentAnswer = await askMasakariSegment(input, showTitle, env.values);
      if (segmentAnswer === BACK) continue;
      masakariValues = segmentAnswer;
    }

    const notices = [
      usesBarbican && hasSpecs(resolve(scenarioPath, '06_barbican'))
        ? `Barbican SSL 인증서 경로: ${effectiveBarbicanSslValues(env.values).SSL_CERT_PATH?.trim() || '(미설정)'}`
        : '',
      includesLiveMigration(targets)
        ? `INT-CON-028 Live 블록 마이그레이션: ${migration.block}`
        : '',
      includesMultiMigration(targets)
        ? `INT-CON-047 다중 마이그레이션: 이동 호스트 ${migration.targetHost} / 블록 마이그레이션: ${migration.block}`
        : '',
      usesClone
        ? `INT-CON-024 복제 일관성 보장 스냅샷: ${cloneConsistentSnapshotLabel(env.values)}`
        : '',
      includesMaintenance(targets)
        ? `INT-CON-048 유지보수 모드: ${maintenanceValues.PW_MAINT_SOURCE_HOST} → ${maintenanceValues.PW_MAINT_TARGET_HOST}`
          + ` / 블록 마이그레이션: ${MAINTENANCE_BLOCK_CHOICES.find(choice => choice.value === maintenanceValues.PW_MAINT_BLOCK)?.label}`
        : '',
      includesOptimalPlacement(targets)
        ? `INT-CON-049 최적배치 호스트 그룹: ${hostGroupValues.PW_HOST_GROUP || FIRST_HOST_GROUP_LABEL} (조회까지만 진행)`
        : '',
      includesHostFilter(targets)
        ? `INT-CON-063 비활성화 호스트: ${disableHostValues.PW_DISABLE_HOST} (그룹 ${disableHostValues.PW_DISABLE_HOST_GROUP}, 끝나면 다시 활성화)`
        : '',
      includesMasakari(targets)
        ? `INT-CON-054 HA 설정: ${masakariValues.PW_MASAKARI_SEGMENT || MASAKARI_FIRST_SEGMENT_LABEL} (화면 캡처만 진행)`
        : '',
      deleteSection
        ? `삭제 회차: ${deleteSection.title} (이 회차에 기록된 자원만 지웁니다)`
        : '',
    ].filter(Boolean);

    return {
      kind: 'run',
      targets: runTargets(targets),
      values: {
        ...env.values,
        ...(individualTarget ? { PW_INDIVIDUAL_SCENARIO: '1' } : {}),
        ...oneTimeMigrationValues,
        ...oneTimeSslValues,
        ...oneTimeCloneValues,
        ...maintenanceValues,
        ...hostGroupValues,
        ...disableHostValues,
        ...masakariValues,
        ...(deleteSection ? sectionRunValues(deleteSection) : {}),
      },
      ...(notices.length > 0 ? { notice: notices.join('\n') } : {}),
      successMessage: '시나리오 수행 성공',
      failureMessage: '시나리오 수행 실패',
      ...(usesMigration ? { clearOneTimeMigration: true } : {}),
      ...(usesBarbican ? { clearOneTimeSsl: true } : {}),
      ...(usesClone ? { clearOneTimeClone: true } : {}),
    };
  }
}

export async function completeContrabassRequest({
  request,
  passed,
  input,
  showTitle,
  rootDir,
  env,
}) {
  // "이번 실행에만 사용" 마이그레이션 설정은 실제로 실행한 뒤(성공·실패 무관) 비운다.
  if (request.clearOneTimeMigration) consumeOneTimeNovaMigration();
  if (request.clearOneTimeSsl) consumeOneTimeBarbicanSsl();
  if (request.clearOneTimeClone) consumeOneTimeClone();
  if (request.afterRun === 'chooseUploadedImage') {
    // 010이 실패해도 004가 ACTIVE까지 확인했으면 묻는다(전체 통과 여부로 거르지 않는다).
    // 여기서 바꾼 IMAGE_NAME은 다음 시나리오 선택 때 refreshTestImage가 런처 세션에 반영한다.
    await chooseContrabassUploadedImage(
      input,
      showTitle,
      rootDir,
      env,
      {
        previous: request.uploadedImageBefore,
        passed,
      },
    );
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
