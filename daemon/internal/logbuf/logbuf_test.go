package logbuf

import (
	"io"
	"testing"
)

func TestClearResetsHistoryAndBusySubscriber(t *testing.T) {
	b := New(2)
	b.SetOutput(io.Discard)
	_, updates, stop := b.Subscribe()
	defer stop()

	for range cap(updates) {
		b.Infof("before clear")
	}
	b.Clear()
	b.Infof("after clear")

	if got := len(updates); got != 2 {
		t.Fatalf("queued events after clear = %d, want reset and new entry", got)
	}
	if event := <-updates; !event.Reset {
		t.Fatalf("first event after clearing = %+v, want reset", event)
	}
	if event := <-updates; event.Reset || event.Message != "after clear" {
		t.Fatalf("next event = %+v, want new entry", event)
	}
	snapshot, _, cancel := b.Subscribe()
	defer cancel()
	if len(snapshot) != 1 || snapshot[0].Message != "after clear" {
		t.Fatalf("new subscriber saw %+v, want only new entry", snapshot)
	}
}
