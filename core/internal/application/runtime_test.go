package application

import (
	"errors"
	"reflect"
	"testing"
)

func TestRuntimeChange(t *testing.T) {
	for _, tt := range []struct {
		name              string
		fail, failRestore string
		want              []string
		cause             error
	}{
		{"publish", "", "", []string{"A>B", "check B", "publish", "accept B"}, nil},
		{"partial apply", "A>B", "", []string{"A>B", "B>A", "check A", "accept A"}, errInjected},
		{"verification", "check B", "", []string{"A>B", "check B", "B>A", "check A", "accept A"}, errInjected},
		{"failed publication", "publish", "", []string{"A>B", "check B", "publish", "B>A", "check A", "accept A"}, ErrPublish},
		{"failed rollback", "publish", "B>A", []string{"A>B", "check B", "publish", "B>A", "invalidate"}, ErrRestore},
		{"unverified rollback", "check B", "check A", []string{"A>B", "check B", "B>A", "check A", "invalidate"}, ErrRestore},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var events []string
			record := func(event string) error {
				events = append(events, event)
				if event == tt.fail || event == tt.failRestore {
					return errInjected
				}
				return nil
			}
			change := RuntimeChange[string]{
				Apply:      func(a, b string) error { return record(a + ">" + b) },
				Verify:     func(v string) error { return record("check " + v) },
				Accept:     func(v string) { record("accept " + v) },
				Invalidate: func() { record("invalidate") },
			}
			err := change.Commit("A", "B", func() error { return record("publish") })
			if !errors.Is(err, tt.cause) || !reflect.DeepEqual(events, tt.want) {
				t.Fatalf("err=%v events=%v", err, events)
			}
		})
	}
}

var errInjected = errors.New("injected failure")

func TestRuntimeChangePanicInvalidatesReceipt(t *testing.T) {
	for _, phase := range []string{"apply", "verify", "publish", "accept", "rollback"} {
		t.Run(phase, func(t *testing.T) {
			var invalidated, attempts int
			inject := func(step string) {
				if phase == step {
					panic("private adapter error")
				}
			}
			change := RuntimeChange[string]{
				Apply: func(from, to string) error {
					attempts++
					if to == "A" {
						inject("rollback")
					}
					inject("apply")
					return nil
				},
				Verify:     func(string) error { inject("verify"); return nil },
				Accept:     func(string) { inject("accept") },
				Invalidate: func() { invalidated++ },
			}
			control := Control{SessionID: "live"}
			mode := "rule"
			cmd := Command{SessionID: "live", Expected: new(uint64), ID: "test_command_1234", Mode: &mode}
			err := control.Execute(cmd, func() error {
				return change.Commit("A", "B", func() error {
					inject("publish")
					if phase == "rollback" {
						return errInjected
					}
					return nil
				})
			})
			if err != ErrRestore || invalidated != 1 || control.Sequence != 1 || control.Last == nil || control.Last.Outcome != "unknown" {
				t.Fatalf("err=%v invalidations=%d receipt=%v", err, invalidated, control.Last)
			}
			if phase != "rollback" && attempts != 1 {
				t.Fatalf("unsafe replay after panic, attempts=%d", attempts)
			}
		})
	}
}

func TestCommandFences(t *testing.T) {
	c := Control{SessionID: "live"}
	mode := "rule"
	cmd := Command{SessionID: "live", Expected: new(uint64), ID: "test_command_1234", Mode: &mode}
	apply := func() error { return ErrRestore }
	if err := c.Execute(cmd, apply); !errors.Is(err, ErrRestore) || c.Last.Outcome != "unknown" {
		t.Fatal(err, c)
	}
	for _, input := range []Command{
		cmd,
		{SessionID: "old", Expected: &c.Sequence, ID: "other_command_1234", Mode: &mode},
		{SessionID: "live", Expected: &c.Sequence, ID: cmd.ID, Mode: &mode},
		{SessionID: "live", Expected: &c.Sequence, ID: "other_command_1234", Mode: &mode, Payload: &mode},
		{SessionID: "live", ID: "other_command_1234", Mode: &mode},
	} {
		err := c.Execute(input, func() error { t.Fatal("invalid command executed"); return nil })
		if err == nil || c.Sequence != 1 || c.Last.Outcome != "unknown" {
			t.Fatal(input, c)
		}
	}
}
