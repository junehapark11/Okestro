package main

import (
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"strconv"
	"strings"

	"github.com/xuri/excelize/v2"
)

var reINT = regexp.MustCompile(`(?i)^INT-`)
var reRunDate = regexp.MustCompile(`^(\d{4})(\d{2})(\d{2})`)

func normResult(raw string) string {
	v := strings.ToUpper(strings.ReplaceAll(strings.TrimSpace(raw), " ", ""))
	if v == "" {
		return ""
	}
	switch v {
	case "BLOCKED", "BLOCK":
		return "BLOCK"
	case "NA", "N.A", "N.A.", "N/A":
		return "N/A"
	}
	if _, ok := resultAllowed[v]; ok {
		return v
	}
	return strings.TrimSpace(raw)
}

func runIDToISODate(runID string) string {
	s := strings.Trim(strings.TrimSpace(runID), `"`)
	if s == "" {
		return ""
	}
	m := reRunDate.FindStringSubmatch(s)
	if m == nil {
		return ""
	}
	y, mo, d := m[1], m[2], m[3]
	mi, err1 := strconv.Atoi(mo)
	di, err2 := strconv.Atoi(d)
	if err1 != nil || err2 != nil || mi < 1 || mi > 12 || di < 1 || di > 31 {
		return ""
	}
	return fmt.Sprintf("%s-%s-%s", y, mo, d)
}

func nonEmptyLines(s string) []string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	raw := strings.Split(s, "\n")
	out := make([]string, 0, len(raw))
	for _, line := range raw {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		out = append(out, line)
	}
	return out
}

func dedupeConsecutiveLines(lines []string) []string {
	if len(lines) == 0 {
		return lines
	}
	out := make([]string, 0, len(lines))
	var prev string
	first := true
	for _, line := range lines {
		if !first && line == prev {
			continue
		}
		out = append(out, line)
		prev = line
		first = false
	}
	return out
}

func formatRemark(result, automation, note string) string {
	atLines := nonEmptyLines(automation)
	noteLines := dedupeConsecutiveLines(nonEmptyLines(note))
	atBlock := strings.Join(atLines, "\n")
	noteBlock := strings.Join(noteLines, "\n")

	if result == "FAIL" {
		switch {
		case atBlock != "" && noteBlock != "":
			return atBlock + "\n\n" + noteBlock
		case atBlock != "":
			return atBlock
		default:
			return noteBlock
		}
	}
	if noteBlock != "" {
		return noteBlock
	}
	return atBlock
}

func normalizeHeader(h string) string {
	h = strings.TrimSpace(h)
	h = strings.TrimPrefix(h, "\ufeff")
	return h
}

func pickCol(fieldMap map[string]int, names ...string) int {
	for _, n := range names {
		if idx, ok := fieldMap[n]; ok {
			return idx
		}
	}
	lower := make(map[string]int, len(fieldMap))
	for k, v := range fieldMap {
		lower[strings.ToLower(k)] = v
	}
	for _, n := range names {
		if idx, ok := lower[strings.ToLower(n)]; ok {
			return idx
		}
	}
	return -1
}

func loadCSVResults(path string) (map[string]rowData, string, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, "", err
	}
	defer f.Close()

	r := csv.NewReader(f)
	r.FieldsPerRecord = -1
	r.LazyQuotes = true

	header, err := r.Read()
	if err != nil {
		return nil, "", fmt.Errorf("CSV 헤더 없음: %w", err)
	}
	fieldMap := make(map[string]int, len(header))
	for i, h := range header {
		fieldMap[normalizeHeader(h)] = i
	}
	cTC := pickCol(fieldMap, "tc_id", "TC ID", "TC_ID")
	cRes := pickCol(fieldMap, "result", "Result", "결과")
	cEnv := pickCol(fieldMap, "environment", "Environment", "환경")
	cAT := pickCol(fieldMap, "automation_id", "automation id", "AT")
	cNote := pickCol(fieldMap, "Note", "note", "NOTE", "비고")
	cRun := pickCol(fieldMap, "source_run_id", "source_run")
	if cTC < 0 || cRes < 0 || cEnv < 0 {
		keys := make([]string, 0, len(fieldMap))
		for k := range fieldMap {
			keys = append(keys, k)
		}
		return nil, "", fmt.Errorf("CSV에 tc_id/result/environment 열 필요. headers=%v", keys)
	}

	get := func(rec []string, idx int) string {
		if idx < 0 || idx >= len(rec) {
			return ""
		}
		return strings.Trim(strings.TrimSpace(rec[idx]), `"`)
	}

	rows := make(map[string]rowData)
	environment := ""
	for {
		rec, err := r.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, "", err
		}
		tc := get(rec, cTC)
		if tc == "" || !reINT.MatchString(tc) {
			continue
		}
		rowEnvironment := get(rec, cEnv)
		if rowEnvironment == "" {
			return nil, "", fmt.Errorf("CSV environment 값 없음 (tc_id=%s)", tc)
		}
		if environment != "" && environment != rowEnvironment {
			return nil, "", fmt.Errorf("CSV에 서로 다른 environment 값이 포함됨: %s, %s", environment, rowEnvironment)
		}
		environment = rowEnvironment
		res := normResult(get(rec, cRes))
		at := get(rec, cAT)
		note := get(rec, cNote)
		rows[tc] = rowData{
			result:      res,
			automation:  at,
			note:        formatRemark(res, at, note),
			performDate: runIDToISODate(get(rec, cRun)),
		}
	}
	return rows, environment, nil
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
			index[tc] = i + 1 // 1-based
		}
	}
	return index, nil
}
