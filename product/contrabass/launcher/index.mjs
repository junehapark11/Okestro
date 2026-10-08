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

    const specs = contrabassSpecFiles(resolve(scenarioPath, scenario));
    if (specs.length === 0) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 개별 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('계속하려면 Enter를 누르세요...');
      continue;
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
      },
    });

    if (selected === BACK) continue;

    const selectedIndex = labels.indexOf(selected);
    return relative(rootDir, specs[selectedIndex]).replaceAll('\\', '/');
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
    await input.question('계속하려면 Enter를 누르세요...');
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
 * INT-CON-045 블록 마이그레이션 사용 여부를 묻는다. Config Drive 사용 여부도 같이 정해진다.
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
    await input.question('계속하려면 Enter를 누르세요...');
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
    }

    if (
      !individualTarget
      && scenario !== '전체'
      && !containsContrabassSpec(resolve(scenarioPath, scenario))
    ) {
      stdout.write(
        `\n${color.yellow}ℹ️ ${scenario}에 실행할 시나리오가 없습니다.${color.reset}\n\n`,
      );
      await input.question('계속하려면 Enter를 누르세요...');
      continue;
    }

    const targets = individualTarget
      ? [individualTarget]
      : scenario === '전체' && flow.directory === 'delete'
        ? [...scenarios]
          .filter(name => containsContrabassSpec(resolve(scenarioPath, name)))
          .reverse()
          .map(name => `${targetRoot}/${name}`)
        : [scenario === '전체' ? targetRoot : `${targetRoot}/${scenario}`];

    let migrationValues = {};
    if (includesMultiMigration(targets)) {
      const hostAnswer = await askMigrationTargetHost(input, showTitle, env.values);
      if (hostAnswer === BACK) continue;
      const blockAnswer = await askBlockMigration(input, showTitle);
      if (blockAnswer === BACK) continue;
      migrationValues = { ...hostAnswer, ...blockAnswer };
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
