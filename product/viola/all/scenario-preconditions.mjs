/*
 * 시나리오 9/11 사전 확인 문구입니다.
 * 단독 실행 문구는 s9_s11.ts 의 scenarioPreconditions 와 같게 유지합니다.
 */
const scenarioPreconditions = {
  s09: {
    label: 'S9',
    number: '9',
    title: '[사전 확인] 시나리오 9 - Helm',
    info: '  ℹ️ MariaDB Helm 배포에 필요한 사전 설정을 확인합니다.',
    promptIndent: '    ',
    notes: [
      '    [엔지니어 확인]',
      '    - Harbor 내에 charts 폴더 생성 및 인증서 확인',
      '    - BIZ Cluster에 FluxCD 설치 확인',
      '    - BIZ Cluster에서 Helm Repository가 Harbor와 Nexus 등록 여부 확인',
      '      (kubectl get helmrepositories.source.toolkit.fluxcd.io -A)',
      '',
      '    [QA 확인]',
      '    - MariaDB chart harbor 업로드 완료',
    ],
    questions: [
      'Helm 관련 설정을 완료했나요?',
    ],
  },
  s11: {
    label: 'S11',
    number: '11',
    title: '[사전 확인] 시나리오 11 - 고객사 CSI / Harbor',
    info: '  ℹ️ MariaDB 배포에 필요한 사전 환경을 확인합니다.',
    promptIndent: '  ',
    notes: [],
    questions: [
      '클러스터에 CSI Driver가 설치되어 있나요?',
      'CSI Driver가 사용할 스토리지 서버가 정상적으로 동작하고 있나요?',
    ],
  },
};

async function askYesNo(
  io,
  question,
  promptIndent,
) {
  const prompt = `${promptIndent}▪ ${question} (y/n, Enter=y) > `;

  while (true) {
    const answer = (
      await io.question(prompt)
    ).trim().toLowerCase();

    if (answer === '' || answer === 'y' || answer === 'n') {
      io.log(`${prompt}${answer === '' ? 'y' : answer}`);
      return answer !== 'n';
    }

    io.write('  y 또는 n을 입력해 주세요.');
  }
}

/*
 * 질문이 모두 y일 때만 true입니다. Enter는 y로 처리합니다.
 */
export async function askScenarioPreconditions(
  scenario,
  io,
) {
  const config = scenarioPreconditions[scenario];
  const stopped = `  ❌ 사전 확인이 완료되지 않아 시나리오 ${config.number}를 진행하지 않습니다.`;
  const rule = '─'.repeat(110);
  const answers = [];

  io.write(rule);
  io.write(config.title);
  io.write(rule);
  io.write('');
  io.write(config.info);
  io.write('');
  config.notes.forEach(line => {
    io.write(line);
  });

  if (config.notes.length > 0) {
    io.write('');
  }

  for (const question of config.questions) {
    answers.push(await askYesNo(
      io,
      question,
      config.promptIndent,
    ));
    io.write('');
  }

  if (answers.some(answer => !answer)) {
    io.write(stopped);
    return false;
  }

  io.write(`[${config.label}] 사전 확인을 통과했습니다.`);
  io.write('');
  return true;
}
