// Package netrefresh coalesces platform network hints into one bounded
// debounced refresh and broadcasts the resulting events to subscribers.
package netrefresh

import (
	"sync"
	"sync/atomic"
	"time"
)

const DefaultDebounce = 500 * time.Millisecond

type Options struct {
	Debounce  time.Duration
	MaxWait   time.Duration
	OnRefresh func(reason string)
}

type Event struct {
	Revision uint64 `json:"revision"`
	Reason   string `json:"reason,omitempty"`
}

type Coordinator struct {
	delay     time.Duration
	maxWait   time.Duration
	onRefresh func(string)
	triggers  chan string
	stop      chan struct{}
	done      chan struct{}
	closeOnce sync.Once
	closed    atomic.Bool
	revision  atomic.Uint64

	subMu       sync.Mutex
	subscribers map[chan Event]struct{}
}

func NewCoordinator(opts Options) *Coordinator {
	if opts.OnRefresh == nil {
		panic("netrefresh: OnRefresh is required")
	}
	delay := opts.Debounce
	if delay <= 0 {
		delay = DefaultDebounce
	}
	maxWait := opts.MaxWait
	if maxWait <= 0 {
		// Platform monitors can emit follow-up route updates for over a second.
		maxWait = delay * 4
	}
	if maxWait < delay {
		maxWait = delay
	}
	c := &Coordinator{
		delay:       delay,
		maxWait:     maxWait,
		onRefresh:   opts.OnRefresh,
		triggers:    make(chan string, 1),
		stop:        make(chan struct{}),
		done:        make(chan struct{}),
		subscribers: make(map[chan Event]struct{}),
	}
	go c.run()
	return c
}

// Trigger is non-blocking and safe to call from OS callbacks and after Close.
func (c *Coordinator) Trigger(reason string) {
	if reason == "" {
		reason = "network"
	}
	select {
	case c.triggers <- reason:
	case <-c.stop:
	default:
	}
}

func (c *Coordinator) Revision() uint64 {
	return c.revision.Load()
}

// Subscribe snapshots the current revision and returns buffered events newer
// than it. Cancel must be called when the subscriber disconnects.
func (c *Coordinator) Subscribe() (uint64, <-chan Event, func()) {
	ch := make(chan Event, 1)
	c.subMu.Lock()
	c.subscribers[ch] = struct{}{}
	revision := c.revision.Load()
	c.subMu.Unlock()
	var once sync.Once
	cancel := func() {
		once.Do(func() {
			c.subMu.Lock()
			delete(c.subscribers, ch)
			c.subMu.Unlock()
		})
	}
	return revision, ch, cancel
}

func (c *Coordinator) Close() {
	c.closed.Store(true)
	c.closeOnce.Do(func() {
		close(c.stop)
		<-c.done
	})
}

func (c *Coordinator) publish(reason string) {
	c.onRefresh(reason)
	c.subMu.Lock()
	defer c.subMu.Unlock()
	event := Event{Revision: c.revision.Add(1), Reason: reason}
	for ch := range c.subscribers {
		select {
		case ch <- event:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- event:
			default:
			}
		}
	}
}

func (c *Coordinator) run() {
	defer close(c.done)
	quiet := time.NewTimer(time.Hour)
	quiet.Stop()
	defer quiet.Stop()
	deadline := time.NewTimer(time.Hour)
	deadline.Stop()
	defer deadline.Stop()
	pending := false
	reason := ""
	for {
		select {
		case next := <-c.triggers:
			if c.closed.Load() {
				return
			}
			reason = next
			if !pending {
				pending = true
				deadline.Reset(c.maxWait)
			}
			quiet.Reset(c.delay)
		case <-quiet.C:
			if c.closed.Load() {
				return
			}
			pending = false
			deadline.Stop()
			c.publish(reason)
		case <-deadline.C:
			if c.closed.Load() {
				return
			}
			pending = false
			quiet.Stop()
			c.publish(reason)
		case <-c.stop:
			return
		}
	}
}
