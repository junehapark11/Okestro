package main

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"github.com/xuri/excelize/v2"
)

const (
	colTC     = 5
	colDate   = 12
	colResult = 13
	colNote   = 15
	startRow  = 5
	headerRow = 4

	summarySheetName  = "1. 요약"
	summaryMetaStart  = 2
	summaryBlockStart = 9
	summaryBlockEnd   = 14
	summaryBlockGap   = 2
	summaryCopyMaxCol = 20
)

var (
	productSheetHints = map[string][]string{
		"contrabass": {"CONTRABASS"},
		"viola":      {"VIOLA"},
		"ceph":       {"SDS+", "CEPH", "sds+"},
	}

	productFilePrefix = map[string]string{
		"contrabass": "CONTRABASS",
		"viola":      "VIOLA",
		"ceph":       "SDS+",
	}

	reINT = regexp.MustCompile(`(?i)^INT-`)
)

func summaryBlockStride() int {
	return (summaryBlockEnd - summaryBlockStart + 1) + summaryBlockGap
}

func colName(n int) string {
	name, err := excelize.ColumnNumberToName(n)
	if err != nil {
		return ""
	}
	return name
}

func findProductSheet(f *excelize.File, product string) (string, error) {
	if _, ok := productSheetHints[product]; !ok {
		return "", fmt.Errorf("알 수 없는 product: %s", product)
	}
	for _, name := range f.GetSheetList() {
		if isProductSheet(name, product) {
			return name, nil
		}
	}
	return "", fmt.Errorf("제품 시트를 찾지 못함 (product=%s). sheets=%v", product, f.GetSheetList())
}

func isProductSheet(sheet, product string) bool {
	u := strings.ToUpper(sheet)
	switch product {
	case "contrabass":
		// "CONTRABASS SDS+" 시트가 일반 CONTRABASS 시트로 오인되지 않도록 구분한다.
		return strings.Contains(u, "CONTRABASS") &&
			!strings.Contains(u, "SDS+") &&
			!strings.Contains(u, "CEPH")
	case "viola":
		return strings.Contains(u, "VIOLA")
	case "ceph":
		return strings.Contains(u, "SDS+") || strings.Contains(u, "CEPH")
	default:
		return false
	}
}

func findSummarySheet(f *excelize.File) (string, error) {
	for _, name := range f.GetSheetList() {
		if name == summarySheetName {
			return name, nil
		}
	}
	return "", fmt.Errorf("요약 시트 없음: %s", summarySheetName)
}

func cellStr(v string) string {
	v = strings.TrimSpace(v)
	if f, err := strconv.ParseFloat(v, 64); err == nil && f == float64(int64(f)) {
		return strconv.FormatInt(int64(f), 10)
	}
	return v
}

func buildTCRowIndex(f *excelize.File, sheet string) (map[string]int, error) {
	rows, err := f.GetRows(sheet)
	if err != nil {
		return nil, err
	}
	index := make(map[string]int)
	tcIdx := colTC - 1
	for i := startRow - 1; i < len(rows); i++ {
		row := rows[i]
		if tcIdx >= len(row) {
			continue
		}
		tc := cellStr(row[tcIdx])
		if tc == "" || !reINT.MatchString(tc) {
			continue
		}
		if _, exists := index[tc]; !exists {
			index[tc] = i + 1
		}
	}
	return index, nil
}

func setCell(f *excelize.File, sheet string, col, row int, val string) error {
	axis := fmt.Sprintf("%s%d", colName(col), row)
	if val == "" {
		return f.SetCellValue(sheet, axis, nil)
	}
	return f.SetCellStr(sheet, axis, val)
}

func getCellStr(f *excelize.File, sheet string, col, row int) (string, error) {
	return getCellContent(f, sheet, col, row), nil
}

// getCellContent reads cell value, resolving merged-cell master when needed.
func getCellContent(f *excelize.File, sheet string, col, row int) string {
	axis := fmt.Sprintf("%s%d", colName(col), row)
	if merges, err := f.GetMergeCells(sheet); err == nil {
		c, r, err := excelize.CellNameToCoordinates(axis)
		if err == nil {
			for _, m := range merges {
				sc, sr, err1 := excelize.CellNameToCoordinates(m.GetStartAxis())
				ec, er, err2 := excelize.CellNameToCoordinates(m.GetEndAxis())
				if err1 != nil || err2 != nil {
					continue
				}
				if c >= sc && c <= ec && r >= sr && r <= er {
					axis = m.GetStartAxis()
					break
				}
			}
		}
	}
	v, err := f.GetCellValue(sheet, axis)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(v)
}

func isNoteHeader(text string) bool {
	return isStrictNoteHeader(text)
}

func isStrictNoteHeader(text string) bool {
	text = strings.TrimSpace(text)
	if text == "" {
		return false
	}
	u := strings.ToUpper(text)
	return strings.Contains(text, "비고") || u == "NOTE" || strings.HasPrefix(u, "NOTE")
}

func isDefectIDHeader(text string) bool {
	text = strings.TrimSpace(text)
	if text == "" {
		return false
	}
	u := strings.ToUpper(text)
	return strings.Contains(text, "관련 결함") || strings.Contains(text, "결함 ID") || strings.Contains(u, "DEFECT")
}

func isNonEnvResultHeader(text string) bool {
	return isStrictNoteHeader(text) || isDefectIDHeader(text)
}

// detectNoteColumn finds the note column from header rows (비고 / Note).
func detectNoteColumn(f *excelize.File, sheet string, envCount int) int {
	// 템플릿 관례: 3행에 "비고" 헤더 (관련 결함 ID 열보다 우선)
	for c := colResult; c <= colResult+15; c++ {
		if isStrictNoteHeader(getCellContent(f, sheet, c, 3)) {
			return c
		}
	}
	for c := colResult; c <= colResult+15; c++ {
		for _, r := range []int{2, 4} {
			if isStrictNoteHeader(getCellContent(f, sheet, c, r)) {
				return c
			}
		}
	}
	return noteColumn(envCount)
}

type sheetLayout struct {
	envCount int
	noteCol  int
}

func detectSheetLayout(f *excelize.File, sheet string) sheetLayout {
	noteCol := detectNoteColumn(f, sheet, 1)
	envCount := 0
	for c := colResult; c < noteCol; c++ {
		h := getCellContent(f, sheet, c, headerRow)
		if h == "" {
			continue
		}
		if isNonEnvResultHeader(h) {
			continue
		}
		envCount++
	}
	if envCount < 1 {
		envCount = 1
	}
	if noteCol <= colResult {
		noteCol = noteColumn(envCount)
	}
	return sheetLayout{envCount: envCount, noteCol: noteCol}
}

func readEnvHeadersFromLayout(f *excelize.File, sheet string, layout sheetLayout) []string {
	names := make([]string, layout.envCount)
	for i := 0; i < layout.envCount; i++ {
		v := getCellContent(f, sheet, colResult+i, headerRow)
		if v == "" {
			v = fmt.Sprintf("망%d", i+1)
		}
		names[i] = v
	}
	return names
}

func isGenericResultHeader(text string) bool {
	text = strings.TrimSpace(text)
	if text == "" {
		return false
	}
	u := strings.ToUpper(text)
	return text == "결과" || u == "RESULT"
}

func envSlugFromProductXlsx(product, path string) string {
	prefix, ok := productFilePrefix[product]
	if !ok || strings.TrimSpace(path) == "" {
		return ""
	}
	base := filepath.Base(path)
	needle := prefix + "_통합테스트결과서_"
	var rest string
	if strings.HasPrefix(base, needle) {
		rest = strings.TrimPrefix(base, needle)
	} else {
		idx := strings.Index(base, "_통합테스트결과서_")
		if idx < 0 {
			return ""
		}
		rest = base[idx+len("_통합테스트결과서_"):]
	}
	rest = strings.TrimSuffix(strings.TrimSuffix(rest, ".xlsx"), ".XLSX")
	if rest == "" || rest == "통합" || strings.HasPrefix(rest, "통합_") {
		return ""
	}
	return rest
}

func resolveEnvHeaderName(header string, index int, singleEnvFallback string) string {
	h := strings.TrimSpace(header)
	if h != "" && !isGenericResultHeader(h) {
		return h
	}
	if index == 0 && singleEnvFallback != "" {
		return singleEnvFallback
	}
	if h != "" {
		return h
	}
	return fmt.Sprintf("망%d", index+1)
}

func resolvedEnvHeaders(src *excelize.File, srcSheet string, layout sheetLayout, singleEnvFallback string) []string {
	raw := readEnvHeadersFromLayout(src, srcSheet, layout)
	for i := range raw {
		raw[i] = resolveEnvHeaderName(raw[i], i, singleEnvFallback)
	}
	return raw
}

func copyCellStyle(f *excelize.File, sheet string, srcCol, dstCol, row int) {
	src := fmt.Sprintf("%s%d", colName(srcCol), row)
	dst := fmt.Sprintf("%s%d", colName(dstCol), row)
	sid, err := f.GetCellStyle(sheet, src)
	if err != nil || sid == 0 {
		return
	}
	_ = f.SetCellStyle(sheet, dst, dst, sid)
}

func readEnvHeaders(f *excelize.File, sheet string, envCount int) []string {
	names := make([]string, envCount)
	for i := 0; i < envCount; i++ {
		v, _ := getCellStr(f, sheet, colResult+i, headerRow)
		if v == "" {
			v = fmt.Sprintf("망%d", i+1)
		}
		names[i] = v
	}
	return names
}

// countResultEnvColumns: row 4의 Result 헤더(M~) 개수. 비고 열 또는 빈 헤더 전까지.
func countResultEnvColumns(f *excelize.File, sheet string) (int, error) {
	maxScan := 12
	count := 0
	for c := colResult; c < colResult+maxScan; c++ {
		h, _ := getCellStr(f, sheet, c, headerRow)
		h3, _ := getCellStr(f, sheet, c, 3)
		combined := strings.TrimSpace(h + " " + h3)
		if combined != "" && isNonEnvResultHeader(combined) {
			break
		}
		if strings.TrimSpace(h) == "" {
			if count > 0 {
				break
			}
			continue
		}
		count++
	}
	if count < 1 {
		count = 1
	}
	return count, nil
}

func noteColumn(envCount int) int {
	if envCount <= 1 {
		return colNote
	}
	return colNote + (envCount - 1)
}

func cloneResultColumnVerticalMerges(f *excelize.File, sheet string, envCount int) error {
	if envCount <= 1 {
		return nil
	}
	merges, err := f.GetMergeCells(sheet)
	if err != nil {
		return err
	}
	existing := make(map[string]struct{}, len(merges))
	type vMerge struct{ startRow, endRow int }
	var mColVertical []vMerge
	for _, m := range merges {
		start := m.GetStartAxis()
		end := m.GetEndAxis()
		sc, sr, err1 := excelize.CellNameToCoordinates(start)
		ec, er, err2 := excelize.CellNameToCoordinates(end)
		if err1 != nil || err2 != nil {
			continue
		}
		key := start + ":" + end
		existing[key] = struct{}{}
		if sc != colResult || ec != colResult || sr == er {
			continue
		}
		mColVertical = append(mColVertical, vMerge{startRow: sr, endRow: er})
	}
	for _, vm := range mColVertical {
		for i := 1; i < envCount; i++ {
			c := colResult + i
			ns := fmt.Sprintf("%s%d", colName(c), vm.startRow)
			ne := fmt.Sprintf("%s%d", colName(c), vm.endRow)
			key := ns + ":" + ne
			if _, ok := existing[key]; ok {
				continue
			}
			if err := f.MergeCell(sheet, ns, ne); err != nil {
				return fmt.Errorf("Result 열 병합 복제 실패 (%s:%s): %w", ns, ne, err)
			}
			existing[key] = struct{}{}
		}
	}
	return nil
}

// copyResultConditionalFormats copies rules scoped to the original result
// column onto each inserted result column. InsertCols only shifts ranges that
// move right, so an M-only rule stays on M.
func copyResultConditionalFormats(f *excelize.File, sheet string, envCount int) error {
	if envCount <= 1 {
		return nil
	}
	formats, err := f.GetConditionalFormats(sheet)
	if err != nil {
		return err
	}
	srcName := colName(colResult)
	type copied struct {
		refs []string
		opts []excelize.ConditionalFormatOptions
	}
	var rules []copied
	for sqref, opts := range formats {
		if len(opts) == 0 {
			continue
		}
		var refs []string
		for _, part := range strings.Fields(strings.ReplaceAll(sqref, ",", " ")) {
			if ref, ok := resultColumnRef(part); ok {
				refs = append(refs, ref)
			}
		}
		if len(refs) == 0 {
			continue
		}
		rules = append(rules, copied{refs: refs, opts: opts})
	}
	for i := 1; i < envCount; i++ {
		dstName := colName(colResult + i)
		for _, rule := range rules {
			shifted := make([]string, len(rule.refs))
			for j, ref := range rule.refs {
				shifted[j] = strings.ReplaceAll(ref, srcName, dstName)
			}
			opts := make([]excelize.ConditionalFormatOptions, len(rule.opts))
			for j, opt := range rule.opts {
				opts[j] = opt
				if opt.Type == "formula" && opt.Criteria != "" {
					opts[j].Criteria = shiftFormulaColumn(opt.Criteria, srcName, dstName)
				}
			}
			if err := f.SetConditionalFormat(sheet, strings.Join(shifted, " "), opts); err != nil {
				return fmt.Errorf("조건부 서식 복사 실패 (%s): %w", dstName, err)
			}
		}
	}
	return nil
}

func resultColumnRef(ref string) (string, bool) {
	ref = strings.ReplaceAll(ref, "$", "")
	parts := strings.Split(ref, ":")
	switch len(parts) {
	case 1:
		c, r, err := excelize.CellNameToCoordinates(parts[0])
		if err != nil || c != colResult {
			return "", false
		}
		return fmt.Sprintf("%s%d", colName(colResult), r), true
	case 2:
		c1, r1, err1 := excelize.CellNameToCoordinates(parts[0])
		c2, r2, err2 := excelize.CellNameToCoordinates(parts[1])
		if err1 != nil || err2 != nil || c1 != colResult || c2 != colResult {
			return "", false
		}
		if r1 > r2 {
			r1, r2 = r2, r1
		}
		name := colName(colResult)
		return fmt.Sprintf("%s%d:%s%d", name, r1, name, r2), true
	default:
		return "", false
	}
}

func shiftFormulaColumn(formula, srcCol, dstCol string) string {
	re := regexp.MustCompile(`(^|[^A-Za-z])(\$?)` + regexp.QuoteMeta(srcCol) + `(\$?[0-9]+)`)
	return re.ReplaceAllString(formula, "${1}${2}"+dstCol+"${3}")
}

func expandResultColumns(f *excelize.File, sheet string, envNames []string) error {
	n := len(envNames)
	if n >= 1 {
		if err := setCell(f, sheet, colResult, headerRow, envNames[0]); err != nil {
			return err
		}
	}
	if n <= 1 {
		return nil
	}
	extra := n - 1
	if err := f.InsertCols(sheet, colName(colResult+1), extra); err != nil {
		return fmt.Errorf("Result 열 삽입 실패: %w", err)
	}
	w, _ := f.GetColWidth(sheet, colName(colResult))
	if w <= 0 {
		w = 9.0
	}
	for i := 0; i < n; i++ {
		c := colResult + i
		_ = f.SetColWidth(sheet, colName(c), colName(c), w)
		_ = setCell(f, sheet, c, headerRow, envNames[i])
		copyCellStyle(f, sheet, colResult, c, headerRow)
		copyCellStyle(f, sheet, colResult, c, 3)
	}
	tcIndex, err := buildTCRowIndex(f, sheet)
	if err != nil {
		return err
	}
	for _, row := range tcIndex {
		for i := 1; i < n; i++ {
			copyCellStyle(f, sheet, colResult, colResult+i, row)
		}
	}
	if err := cloneResultColumnVerticalMerges(f, sheet, n); err != nil {
		return err
	}
	return copyResultConditionalFormats(f, sheet, n)
}
