package netrefresh

import (
	"testing"
	"time"
)

func receiveEvent(t *testing.T, ch <-chan Event) Event {
	t.Helper()
	select {
	case event := <-ch:
		return event
	case <-time.After(4 * time.Second):
		t.Fatal("timed out waiting for network event")
		return Event{}
	}
}

func TestCoordinatorCoalescesBurstAndBroadcasts(t *testing.T) {
	refreshes := make(chan string, 4)
	c := NewCoordinator(Options{
		Debounce: 40 * time.Millisecond,
		MaxWait:  120 * time.Millisecond,
		OnRefresh: func(reason string) {
			refreshes <- reason
		},
	})
	defer c.Close()
	revision, events, cancel := c.Subscribe()
	if revision != 0 || c.Revision() != 0 {
		t.Fatalf("initial revision = %d/%d, want 0", revision, c.Revision())
	}
	defer cancel()

	c.Trigger("route")
	c.Trigger("link")
	select {
	case reason := <-refreshes:
		if reason == "" {
			t.Fatal("empty refresh reason")
		}
	case <-time.After(4 * time.Second):
		t.Fatal("burst did not refresh")
	}
	event := receiveEvent(t, events)
	if event.Revision != 1 || event.Reason == "" {
		t.Fatalf("event = %+v, want revision 1 with reason", event)
	}
	if got := c.Revision(); got != 1 {
		t.Fatalf("revision = %d, want 1", got)
	}
	select {
	case reason := <-refreshes:
		t.Fatalf("burst produced a second refresh: %q", reason)
	case <-time.After(140 * time.Millisecond):
	}

	latest, second, cancelSecond := c.Subscribe()
	defer cancelSecond()
	if latest != 1 {
		t.Fatalf("new subscriber revision = %d, want 1", latest)
	}
	c.Trigger("address")
	if event := receiveEvent(t, events); event.Revision != 2 {
		t.Fatalf("first subscriber event = %+v", event)
	}
	if event := receiveEvent(t, second); event.Revision != 2 {
		t.Fatalf("second subscriber event = %+v", event)
	}
	cancel()
	cancel()
}

func TestCoordinatorContinuousEventsRespectMaxWait(t *testing.T) {
	refreshes := make(chan string, 1)
	c := NewCoordinator(Options{
		Debounce: 80 * time.Millisecond,
		MaxWait:  200 * time.Millisecond,
		OnRefresh: func(reason string) {
			refreshes <- reason
		},
	})
	defer c.Close()
	stop := make(chan struct{})
	defer close(stop)
	go func() {
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
				c.Trigger("flap")
			}
		}
	}()
	select {
	case <-refreshes:
	case <-time.After(time.Second):
		t.Fatal("continuous events starved refresh past MaxWait")
	}
}

func TestCoordinatorCloseIsIdempotentAndRejectsLateTriggers(t *testing.T) {
	refreshes := make(chan string, 1)
	c := NewCoordinator(Options{
		Debounce: 20 * time.Millisecond,
		OnRefresh: func(reason string) {
			refreshes <- reason
		},
	})
	c.Close()
	c.Close()
	c.Trigger("late")
	time.Sleep(100 * time.Millisecond)
	select {
	case reason := <-refreshes:
		t.Fatalf("refresh ran after Close: %q", reason)
	default:
	}
}
