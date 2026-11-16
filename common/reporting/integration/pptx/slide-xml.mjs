// 슬라이드 XML 문자열 편집 — 템플릿 도형 이름(case-metadata-0, evidence-and-steps-0 …) 기준
import {
  escapeXml,
  unescapeXml,
} from './package.mjs';

const NS_A = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const NS_R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

const PARAGRAPH = /<a:p(?:\s[^>]*)?>[\s\S]*?<\/a:p>|<a:p\s*\/>/g;
const RUN_PROPS = /<a:rPr\b[^>]*\/>|<a:rPr\b[^>]*>[\s\S]*?<\/a:rPr>/;
const PARA_PROPS = /<a:pPr\b[^>]*\/>|<a:pPr\b[^>]*>[\s\S]*?<\/a:pPr>/;
const END_PARA_PROPS = /<a:endParaRPr\b[^>]*\/>|<a:endParaRPr\b[^>]*>[\s\S]*?<\/a:endParaRPr>/;

export function textOf(xml) {
  return [...String(xml).matchAll(PARAGRAPH)]
    .map(p => [...p[0].matchAll(/<a:t(?:\s[^>]*)?>([^<]*)<\/a:t>/g)].map(m => unescapeXml(m[1])).join(''))
    .join('\n');
}

// --- 도형 찾기 ---

const TOP_LEVEL_SHAPE = /<p:(sp|pic|graphicFrame|grpSp|cxnSp)>[\s\S]*?<\/p:\1>/g;

/** spTree 바로 아래 도형 목록 (템플릿에는 그룹이 없어 중첩을 고려하지 않음) */
export function listShapes(xml) {
  return [...xml.matchAll(TOP_LEVEL_SHAPE)].map(m => ({
    kind: m[1],
    xml: m[0],
    start: m.index,
    end: m.index + m[0].length,
    name: unescapeXml(m[0].match(/<p:cNvPr\s[^>]*name="([^"]*)"/)?.[1] ?? ''),
  }));
}

/** 이름이 같거나 `이름-번호`(슬라이드마다 붙는 일련번호)인 첫 도형 */
export function findShape(xml, name) {
  const numbered = new RegExp(`^${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}-\\d+$`);
  return listShapes(xml).find(s => s.name === name || numbered.test(s.name)) ?? null;
}

export function hasShape(xml, name) {
  return findShape(xml, name) !== null;
}

export function replaceShape(xml, shape, newShapeXml) {
  return xml.slice(0, shape.start) + newShapeXml + xml.slice(shape.end);
}

export function removeShape(xml, name) {
  const shape = findShape(xml, name);
  return shape ? replaceShape(xml, shape, '') : xml;
}

export function shapeFrame(shapeXml) {
  const off = shapeXml.match(/<a:off\s+x="(-?\d+)"\s+y="(-?\d+)"/);
  const ext = shapeXml.match(/<a:ext\s+cx="(\d+)"\s+cy="(\d+)"/);

  return {
    x: Number(off?.[1] ?? 0),
    y: Number(off?.[2] ?? 0),
    w: Number(ext?.[1] ?? 0),
    h: Number(ext?.[2] ?? 0),
  };
}

export function nextShapeId(xml) {
  const ids = [...xml.matchAll(/<p:cNvPr\s[^>]*\bid="(\d+)"/g)].map(m => Number(m[1]));
  return Math.max(1, ...ids) + 1;
}

export function appendShapes(xml, shapesXml) {
  return xml.replace('</p:spTree>', () => `${shapesXml}</p:spTree>`);
}

// --- 표 ---

export function tableRows(frameXml) {
  return [...frameXml.matchAll(/<a:tr\s[^>]*>[\s\S]*?<\/a:tr>/g)].map(m => ({
    xml: m[0],
    start: m.index,
    end: m.index + m[0].length,
    height: Number(m[0].match(/^<a:tr\s[^>]*h="(\d+)"/)?.[1] ?? 0),
  }));
}

export function tableCells(xml) {
  return [...xml.matchAll(/<a:tc(?:\s[^>]*)?>[\s\S]*?<\/a:tc>/g)].map(m => ({
    xml: m[0],
    start: m.index,
    end: m.index + m[0].length,
    text: textOf(m[0]).trim(),
  }));
}

export function gridColumns(frameXml) {
  return [...frameXml.matchAll(/<a:gridCol\s+w="(\d+)"/g)].map(m => Number(m[1]));
}

function withRunColor(rPr, color) {
  if (!color) {
    return rPr;
  }

  const fill = `<a:solidFill><a:srgbClr val="${color}" /></a:solidFill>`;
  const selfClosing = rPr.match(/^<a:rPr\b([^>]*?)\s*\/>$/);

  if (selfClosing) {
    return `<a:rPr${selfClosing[1]}>${fill}</a:rPr>`;
  }

  const cleaned = rPr.replace(/<a:solidFill>[\s\S]*?<\/a:solidFill>/, '');
  return cleaned.replace(/^(<a:rPr\b[^>]*>)/, `$1${fill}`);
}

/** 텍스트 본문(txBody)의 문단을 새 텍스트로 교체 — 첫 문단·첫 런의 서식을 유지 */
export function setBodyText(containerXml, text, { color, bold } = {}) {
  const body = containerXml.match(/<(a|p):txBody>([\s\S]*?)<\/\1:txBody>/);

  if (!body) {
    return containerXml;
  }

  const paragraphs = [...body[2].matchAll(PARAGRAPH)].map(m => m[0]);
  const first = paragraphs[0] ?? '<a:p />';
  const pPr = first.match(PARA_PROPS)?.[0] ?? '';
  let rPr = paragraphs.map(p => p.match(RUN_PROPS)?.[0]).find(Boolean)
    ?? first.match(END_PARA_PROPS)?.[0]?.replace(/^<a:endParaRPr/, '<a:rPr').replace(/<\/a:endParaRPr>$/, '</a:rPr>')
    ?? '<a:rPr />';

  rPr = withRunColor(rPr, color);

  if (bold !== undefined) {
    rPr = /\sb="[01]"/.test(rPr)
      ? rPr.replace(/\sb="[01]"/, ` b="${bold ? 1 : 0}"`)
      : rPr.replace(/^<a:rPr\b/, `<a:rPr b="${bold ? 1 : 0}"`);
  }

  // 템플릿은 문단마다 xmlns:a 를 선언하므로 첫 문단 여는 태그(속성 포함)를 그대로 사용
  const pOpen = `<a:p${first.match(/^<a:p(\s[^>]*?)?\s*\/?>/)?.[1] ?? ''}>`;
  const lines = String(text ?? '').split('\n');
  const newParagraphs = lines.map(line => (
    line
      ? `${pOpen}${pPr}<a:r>${rPr}<a:t>${escapeXml(line)}</a:t></a:r></a:p>`
      : `${pOpen}${pPr}</a:p>`
  )).join('');

  const head = body[2].slice(0, body[2].search(PARAGRAPH) === -1 ? body[2].length : body[2].search(PARAGRAPH));
  const newBody = `<${body[1]}:txBody>${head}${newParagraphs}</${body[1]}:txBody>`;

  return containerXml.replace(body[0], () => newBody);
}

/**
 * 표에서 `label` 셀 바로 다음 셀의 텍스트를 바꿉니다. (예: 'TC_ID' → 'INT-CON-001')
 * @returns {string} 바뀐 XML (label이 없으면 그대로)
 */
export function setCellAfterLabel(xml, label, text, options) {
  const cells = tableCells(xml);
  const index = cells.findIndex(c => c.text === label);

  if (index === -1 || !cells[index + 1]) {
    return xml;
  }

  const target = cells[index + 1];
  return xml.slice(0, target.start) + setBodyText(target.xml, text, options) + xml.slice(target.end);
}

export function cellAfterLabel(xml, label) {
  const cells = tableCells(xml);
  const index = cells.findIndex(c => c.text === label);
  return index === -1 ? null : cells[index + 1]?.text ?? null;
}

/** 표에서 텍스트가 `match`(문자열 또는 정규식)에 맞는 첫 셀의 텍스트를 바꿉니다. */
export function setCellMatching(xml, match, text, options) {
  const cells = tableCells(xml);
  const target = cells.find(c => (
    typeof match === 'string' ? c.text === match : match.test(c.text)
  ));

  if (!target) {
    return xml;
  }

  return xml.slice(0, target.start) + setBodyText(target.xml, text, options) + xml.slice(target.end);
}

/** 도형(이름) 안 텍스트 교체 */
export function setShapeText(xml, name, text, options) {
  const shape = findShape(xml, name);

  if (!shape) {
    return xml;
  }

  return replaceShape(xml, shape, setBodyText(shape.xml, text, options));
}

// --- 새 도형 ---

export function pictureXml({
  id,
  name,
  descr,
  rid,
  x,
  y,
  cx,
  cy,
}) {
  return `<p:pic><p:nvPicPr><p:cNvPr id="${id}" name="${escapeXml(name)}" descr="${escapeXml(descr)}" />`
    + '<p:cNvPicPr><a:picLocks noChangeAspect="1" xmlns:a="' + NS_A + '" /></p:cNvPicPr><p:nvPr /></p:nvPicPr>'
    + `<p:blipFill><a:blip r:embed="${rid}" xmlns:a="${NS_A}" xmlns:r="${NS_R}" />`
    + `<a:stretch xmlns:a="${NS_A}"><a:fillRect /></a:stretch></p:blipFill>`
    + `<p:spPr><a:xfrm xmlns:a="${NS_A}"><a:off x="${Math.round(x)}" y="${Math.round(y)}" /><a:ext cx="${Math.round(cx)}" cy="${Math.round(cy)}" /></a:xfrm>`
    + `<a:prstGeom prst="rect" xmlns:a="${NS_A}"><a:avLst /></a:prstGeom>`
    + `<a:ln w="6350" xmlns:a="${NS_A}"><a:solidFill><a:srgbClr val="C7CBD1" /></a:solidFill></a:ln></p:spPr></p:pic>`;
}

export function textBoxXml({
  id,
  name,
  text,
  x,
  y,
  cx,
  cy,
  size = 800,
  color = '5F6368',
  align = 'ctr',
  bold = false,
}) {
  return `<p:sp><p:nvSpPr><p:cNvPr id="${id}" name="${escapeXml(name)}" /><p:cNvSpPr txBox="1" /><p:nvPr /></p:nvSpPr>`
    + `<p:spPr><a:xfrm xmlns:a="${NS_A}"><a:off x="${Math.round(x)}" y="${Math.round(y)}" /><a:ext cx="${Math.round(cx)}" cy="${Math.round(cy)}" /></a:xfrm>`
    + `<a:prstGeom prst="rect" xmlns:a="${NS_A}"><a:avLst /></a:prstGeom><a:noFill xmlns:a="${NS_A}" /></p:spPr>`
    + `<p:txBody><a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0" anchor="ctr" xmlns:a="${NS_A}"><a:normAutofit /></a:bodyPr>`
    + `<a:lstStyle xmlns:a="${NS_A}" /><a:p xmlns:a="${NS_A}"><a:pPr algn="${align}" /><a:r><a:rPr lang="ko-KR" sz="${size}" b="${bold ? 1 : 0}">`
    + `<a:solidFill><a:srgbClr val="${color}" /></a:solidFill><a:latin typeface="Pretendard" /><a:ea typeface="Pretendard" /><a:cs typeface="Pretendard" /></a:rPr>`
    + `<a:t>${escapeXml(text)}</a:t></a:r></a:p></p:txBody></p:sp>`;
}
