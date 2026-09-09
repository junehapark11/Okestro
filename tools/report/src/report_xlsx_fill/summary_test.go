package main

import "testing"

func TestRetargetCountIFColumn(t *testing.T) {
	sheet := "2-2. 테스트시나리오_VIOLA"
	in := `COUNTIF('2-2. 테스트시나리오_VIOLA'!$M$5:$M$999,"PASS")`
	got := retargetCountIFColumn(in, sheet, "N")
	want := `COUNTIF('2-2. 테스트시나리오_VIOLA'!$N$5:$N$999,"PASS")`
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}
	// other product unchanged
	other := `COUNTIF('2-1. 테스트시나리오_CONTRABASS'!$M$5:$M$756,"FAIL")`
	if retargetCountIFColumn(other, sheet, "N") != other {
		t.Fatalf("other sheet should stay: %q", retargetCountIFColumn(other, sheet, "N"))
	}
}

func TestShiftFormulaRows(t *testing.T) {
	in := `IFERROR((C12+D12+E12+F12)/G12,"-")`
	got := shiftFormulaRows(in, 9, 14, 8)
	want := `IFERROR((C20+D20+E20+F20)/G20,"-")`
	if got != want {
		t.Fatalf("got %q want %q", got, want)
	}
}
